// The C++ side of src/native.agc, over RocksDB.

#include <fcntl.h>

#include <algorithm>
#include <cerrno>
#include <charconv>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <mutex>
#include <shared_mutex>
#include <string>
#include <string_view>
#include <system_error>
#include <thread>

#include "rocksdb/cache.h"
#include "rocksdb/db.h"
#include "rocksdb/filter_policy.h"
#include "rocksdb/table.h"
#include "rocksdb/utilities/checkpoint.h"
#include "rocksdb/write_batch.h"

#define ROCKSDB_NATIVE_IMPLEMENTATION
#include "rocksdb_native.h"

#ifndef _WIN32
#include <unistd.h>
#endif

struct Database {
  // Empty once closed. A call holds the shared side, so `close` waits for the calls under way.
  std::unique_ptr<rocksdb::DB> db;
  std::shared_mutex lock;
  // Held by a checkpoint: two to one path would mix their files.
  std::mutex checkpoint;
};

struct rocksdb_Db_state {
  Database *database;
};

namespace {

namespace fs = std::filesystem;

// The keys and values of a page stop here, so that a scan of large values does not fill the memory.
constexpr size_t PAGE_BYTES = 4 << 20;
constexpr size_t CACHE_BYTES = 64 << 20;
constexpr size_t WRITE_BUFFER_BYTES = 32 << 20;
constexpr int OPEN_FILES = 512;
constexpr size_t LOG_FILE_BYTES = 10 << 20;
// RocksDB adds the lengths of a key and its value in 32 bits, and writes past its buffer when the sum does not fit.
constexpr size_t ENTRY_BYTES = 1 << 30;

constexpr bool too_large(size_t key, size_t value) { return key > ENTRY_BYTES || value > ENTRY_BYTES - key; }
static_assert(!too_large(10, ENTRY_BYTES - 10));
static_assert(too_large(11, ENTRY_BYTES - 10));
static_assert(too_large(10, 4'294'967'280));
static_assert(too_large(SIZE_MAX, SIZE_MAX));

struct Failure {
  const char *kind;
  std::string text;
};

// The length of the UTF-8 character that `text` starts with, or 0 when it starts with none.
size_t character(std::string_view text) {
  auto byte = [&](size_t at) { return at < text.size() ? static_cast<unsigned char>(text[at]) : 0; };
  int first = byte(0), second = byte(1);
  if (first < 0x80) return 1;
  size_t length = first < 0xC2 || first > 0xF4 ? 0 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4;
  // The long forms of shorter characters, the surrogates, and what is above U+10FFFF.
  if ((first == 0xE0 && second < 0xA0) || (first == 0xED && second > 0x9F)) return 0;
  if ((first == 0xF0 && second < 0x90) || (first == 0xF4 && second > 0x8F)) return 0;
  for (size_t at = 1; at < length; at++)
    if ((byte(at) & 0xC0) != 0x80) return 0;
  return length;
}

// The name of a file and an error of Windows can have any bytes, and the VM ends the program for an error that is not
// UTF-8.
an_term failed(an_env *env, const char *kind, std::string_view text) {
  std::string clean;
  while (!text.empty()) {
    size_t length = character(text);
    clean += length ? text.substr(0, length) : "?";
    text.remove_prefix(std::max<size_t>(length, 1));
  }
  return an_error_kind(env, kind, clean.data(), clean.size(), nullptr, nullptr, 0);
}

// Every call runs in here, since an exception must not reach the C frames of the VM. One in a thread of RocksDB still
// ends the process: nothing here can catch it.
template <class Call>
an_term guarded(an_env *env, Call call) noexcept {
  try {
    return call();
  } catch (const Failure &failure) {
    return failed(env, failure.kind, failure.text);
  } catch (const std::system_error &error) {
    return failed(env, "rocksdb.io", error.what());
  } catch (const std::exception &error) {
    return failed(env, "rocksdb.failed", error.what());
  } catch (...) {
    return failed(env, "rocksdb.failed", "an unknown C++ exception");
  }
}

template <class Call>
an_term with_open(rocksdb_Db_state *state, Call call) {
  std::shared_lock hold(state->database->lock);
  if (!state->database->db) throw Failure{"rocksdb.closed", "the database is closed"};
  return call(*state->database->db);
}

void check(const rocksdb::Status &status) {
  if (status.ok()) return;
  std::string text = status.ToString();
  auto has = [&](const char *part) { return text.find(part) != text.npos; };
  const char *kind = "rocksdb.failed";
  if (status.IsCorruption()) kind = "rocksdb.corrupt";
  if (status.IsInvalidArgument()) kind = "rocksdb.invalid";
  // RocksDB has no code of its own for a lock that is taken. The last text is the one of Windows.
  if (status.IsIOError()) {
    bool locked = has("lock hold by current process") || has("While lock file") || has("Failed to create lock file");
    kind = locked ? "rocksdb.locked" : "rocksdb.io";
  }
  throw Failure{kind, std::move(text)};
}

fs::path as_path(std::string_view text) { return fs::path(std::u8string(text.begin(), text.end())); }

std::string as_text(const fs::path &path) {
  std::u8string text = path.u8string();
  return std::string(text.begin(), text.end());
}

std::string checked_path(ng_str path) {
  std::string text(path.data, path.len);
  if (text.find('\0') != text.npos) throw Failure{"rocksdb.invalid", "the path has a NUL"};
  return text;
}

// With too few free descriptors RocksDB throws in the middle of an open while it holds the lock of the database, and
// the destructor of the database then waits for that lock forever.
void check_spare_descriptors() {
#ifndef _WIN32
  struct Spare {
    int files[32];
    int count = 0;
    ~Spare() {
      while (count > 0) ::close(files[--count]);
    }
  } spare;
  for (int &file : spare.files) {
    file = ::open("/dev/null", O_RDONLY | O_CLOEXEC);
    if (file < 0)
      throw std::system_error(errno, std::generic_category(), "cannot open a database without 32 free descriptors");
    spare.count++;
  }
#endif
}

// RocksDB would start an empty database over the files of one that lost its `CURRENT`. A first open that was killed
// leaves `MANIFEST-000001` alone; a later one and a table exist only after a `CURRENT`, so the folder is read before it.
bool lost_current(const fs::path &folder) {
  constexpr std::string_view MANIFEST = "MANIFEST-";
  bool was_open = false;
  for (const auto &file : fs::directory_iterator(folder)) {
    std::string name = as_text(file.path().filename());
    uint64_t number = 0;
    if (name.starts_with(MANIFEST)) std::from_chars(name.data() + MANIFEST.size(), name.data() + name.size(), number);
    was_open = was_open || number > 1 || name.ends_with(".sst");
  }
  return was_open && !fs::exists(folder / "CURRENT");
}

rocksdb::Options options() {
  rocksdb::BlockBasedTableOptions table;
  table.block_cache = rocksdb::NewLRUCache(CACHE_BYTES);
  table.filter_policy.reset(rocksdb::NewBloomFilterPolicy(10, false));
  rocksdb::Options options;
  options.create_if_missing = true;
  options.compression = rocksdb::kLZ4Compression;
  options.write_buffer_size = WRITE_BUFFER_BYTES;
  options.max_open_files = OPEN_FILES;
  options.keep_log_file_num = 2;
  options.max_log_file_size = LOG_FILE_BYTES;
  options.table_factory.reset(rocksdb::NewBlockBasedTableFactory(table));
  return options;
}

// The VM frees it on a thread that runs tasks, and closing one that the program left open can flush for seconds.
void free_db(void *state) noexcept {
  Database *database = static_cast<rocksdb_Db_state *>(state)->database;
  if (!database || !database->db) {
    delete database;
    return;
  }
  try {
    std::thread([database] { delete database; }).detach();
  } catch (...) {
    delete database;
  }
}

rocksdb::Slice slice(ng_buf buf) {
  return buf.len ? rocksdb::Slice(reinterpret_cast<const char *>(buf.data), buf.len) : rocksdb::Slice();
}

ng_buf bytes(const rocksdb::Slice &slice) { return {reinterpret_cast<const uint8_t *>(slice.data()), slice.size()}; }

void check_size(ng_buf key, size_t value) {
  if (too_large(key.len, value))
    throw Failure{"rocksdb.invalid", "a key and its value have more than 1 GiB together"};
}

// The first key above every key that starts with `prefix`; empty when no key is (a prefix of 0xFF bytes only).
std::string prefix_end(std::string prefix) {
  while (!prefix.empty() && prefix.back() == '\xFF') prefix.pop_back();
  if (!prefix.empty()) prefix.back()++;
  return prefix;
}

bool inside(const fs::path &folder, const fs::path &path) {
  fs::path parent = path.has_parent_path() ? path.parent_path() : fs::path(".");
  std::error_code error;
  parent = fs::canonical(parent, error);
  // Not by name: some systems have two names for a folder that differ in case.
  while (!error && !fs::equivalent(folder, parent, error)) {
    if (parent == parent.parent_path()) return false;
    parent = parent.parent_path();
  }
  return !error;
}

}  // namespace

an_term rocksdb_open(an_env *env, ng_str path) {
  return guarded(env, [&] {
    fs::path folder = as_path(checked_path(path));
    fs::create_directories(folder);
    // The one name of the folder: RocksDB keeps two opens of a folder apart by its name.
    folder = fs::canonical(folder);
    if (lost_current(folder))
      throw Failure{"rocksdb.corrupt", "the database in " + as_text(folder) + " has no CURRENT file"};
    check_spare_descriptors();
    auto database = std::make_unique<Database>();
    check(rocksdb::DB::Open(options(), as_text(folder), &database->db));
    an_term db;
    rocksdb_Db_state *state = rocksdb_Db_new(env, &db);
    if (state) state->database = database.release();
    return rocksdb_result_Db_ok(env, db);
  });
}

an_term rocksdb_close(an_env *env, rocksdb_Db_state *state) {
  return guarded(env, [&] {
    std::unique_lock hold(state->database->lock);
    state->database->db.reset();
    return rocksdb_result_Void_ok(env, an_void(env));
  });
}

an_term rocksdb_get(an_env *env, rocksdb_Db_state *state, ng_buf key) {
  return guarded(env, [&] {
    return with_open(state, [&](rocksdb::DB &db) {
      rocksdb::PinnableSlice value;
      rocksdb::Status status = db.Get({}, db.DefaultColumnFamily(), slice(key), &value);
      if (status.IsNotFound()) return rocksdb_result_optional_Bytes_ok(env, an_none(env));
      check(status);
      return rocksdb_result_optional_Bytes_ok(env, rocksdb_optional_Bytes_some(env, bytes(value)));
    });
  });
}

an_term rocksdb_write(an_env *env, rocksdb_Db_state *state, rocksdb_list_Write writes, bool sync) {
  return guarded(env, [&] {
    rocksdb::WriteBatch batch;
    rocksdb_Write write;
    int more;
    while ((more = rocksdb_list_Write_next(env, &writes, &write)) > 0) {
      if (write.tag == ROCKSDB_Write_Put) {
        const auto &put = write.as.Put;
        check_size(put._0, put._1.len);
        check(batch.Put(slice(put._0), slice(put._1)));
      } else {
        check_size(write.as.Delete._0, 0);
        check(batch.Delete(slice(write.as.Delete._0)));
      }
    }
    if (more < 0) return an_void(env);
    return with_open(state, [&](rocksdb::DB &db) {
      rocksdb::WriteOptions options;
      options.sync = sync;
      check(db.Write(options, &batch));
      return rocksdb_result_Void_ok(env, an_void(env));
    });
  });
}

an_term rocksdb_scan(an_env *env, rocksdb_Db_state *state, ng_buf prefix, rocksdb_optional_Bytes after,
                     int64_t limit) {
  return guarded(env, [&] {
    if (limit < 1)
      throw Failure{"rocksdb.invalid", "the limit of a page must be at least 1, got " + std::to_string(limit)};
    std::string start = slice(prefix).ToString();
    std::string end = prefix_end(start);
    rocksdb::Slice bound(end);
    // The next key in byte order.
    if (after.some) start = std::max(start, slice(after.value).ToString() + '\0');
    return with_open(state, [&](rocksdb::DB &db) {
      rocksdb::ReadOptions options;
      if (!end.empty()) options.iterate_upper_bound = &bound;
      std::unique_ptr<rocksdb::Iterator> entries(db.NewIterator(options));
      rocksdb_list_Entry_builder page;
      rocksdb_list_Entry_begin(env, &page, 0);
      size_t size = 0;
      int64_t count = 0;
      for (entries->Seek(start); entries->Valid() && count < limit; entries->Next(), count++) {
        size += entries->key().size() + entries->value().size();
        if (size > PAGE_BYTES && count > 0) break;
        rocksdb_list_Entry_push(env, &page, {bytes(entries->key()), bytes(entries->value())});
      }
      check(entries->status());
      return rocksdb_result_list_Entry_ok(env, rocksdb_list_Entry_end(env, &page));
    });
  });
}

an_term rocksdb_checkpoint(an_env *env, rocksdb_Db_state *state, ng_str path) {
  return guarded(env, [&] {
    std::string target = checked_path(path);
    std::string name = target.substr(0, target.find_last_not_of('/') + 1);
    std::lock_guard one(state->database->checkpoint);
    return with_open(state, [&](rocksdb::DB &db) {
      if (inside(as_path(db.GetName()), as_path(name)))
        throw Failure{"rocksdb.invalid", "a checkpoint cannot be inside its database"};
      // RocksDB builds a checkpoint in this folder, and first deletes the files that it finds there.
      std::string staging = name + ".tmp";
      std::error_code error;
      if (fs::exists(fs::symlink_status(as_path(staging), error)))
        throw Failure{"rocksdb.invalid", "a checkpoint is built in " + staging +
                                             ", which exists: remove it if a checkpoint that was cut left it"};
      rocksdb::Checkpoint *made = nullptr;
      rocksdb::Status status = rocksdb::Checkpoint::Create(&db, &made);
      std::unique_ptr<rocksdb::Checkpoint> checkpoint(made);
      check(status);
      check(checkpoint->CreateCheckpoint(target));
      return rocksdb_result_Void_ok(env, an_void(env));
    });
  });
}

#define ROCKSDB_Db_FREE free_db
ROCKSDB_NATIVE_MODULE(NULL)
