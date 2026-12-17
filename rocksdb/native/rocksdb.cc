// The C++ side of src/native.agc, over RocksDB. Every call goes through `guarded`, so no exception of this thread
// reaches the VM. One in a thread of RocksDB still ends the process: nothing here can catch it.

#include <charconv>
#include <filesystem>
#include <memory>
#include <shared_mutex>
#include <string>
#include <system_error>
#include <thread>

#include "rocksdb/cache.h"
#include "rocksdb/db.h"
#include "rocksdb/filter_policy.h"
#include "rocksdb/table.h"
#include "rocksdb/write_batch.h"

#define ROCKSDB_NATIVE_IMPLEMENTATION
#include "rocksdb_native.h"

namespace fs = std::filesystem;

namespace {

struct Database {
  // Empty once closed. A call holds the shared side, so `close` waits for the calls under way.
  std::shared_mutex lock;
  std::unique_ptr<rocksdb::DB> db;
};

struct Failure {
  const char *kind;
  std::string text;
};

an_term failed(an_env *env, const char *kind, const std::string &text) {
  return an_error_kind(env, kind, text.data(), text.size(), nullptr, nullptr, 0);
}

template <class Call>
an_term guarded(an_env *env, Call call) {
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

void check(const rocksdb::Status &status) {
  if (status.ok()) return;
  std::string text = status.ToString();
  const char *kind = "rocksdb.failed";
  if (status.IsCorruption()) kind = "rocksdb.corrupt";
  if (status.IsInvalidArgument()) kind = "rocksdb.invalid";
  if (status.IsIOError()) {
    // RocksDB has no code of its own for a lock that is taken.
    bool locked = text.find("lock hold by current process") != text.npos || text.find("While lock file") != text.npos;
    kind = locked ? "rocksdb.locked" : "rocksdb.io";
  }
  throw Failure{kind, text};
}

// RocksDB would start an empty database over the files of one that lost its `CURRENT`. A first open that was killed
// leaves `MANIFEST-000001` alone; the later ones exist only after a `CURRENT`, so the folder is read before it.
bool lost_current(const fs::path &folder) {
  const std::string prefix = "MANIFEST-";
  bool was_open = false;
  for (const auto &file : fs::directory_iterator(folder)) {
    std::string name = file.path().filename().string();
    uint64_t number = 0;
    if (name.rfind(prefix, 0) == 0) std::from_chars(name.data() + prefix.size(), name.data() + name.size(), number);
    was_open = was_open || number > 1;
  }
  return was_open && !fs::exists(folder / "CURRENT");
}

rocksdb::Options options() {
  rocksdb::BlockBasedTableOptions table;
  table.block_cache = rocksdb::NewLRUCache(64 << 20);
  table.filter_policy.reset(rocksdb::NewBloomFilterPolicy(10, false));
  rocksdb::Options options;
  options.create_if_missing = true;
  options.compression = rocksdb::kLZ4Compression;
  options.write_buffer_size = 32 << 20;
  options.max_open_files = 512;
  options.keep_log_file_num = 2;
  options.max_log_file_size = 10 << 20;
  options.table_factory.reset(rocksdb::NewBlockBasedTableFactory(table));
  return options;
}

rocksdb::Slice slice(ng_buf buf) { return {reinterpret_cast<const char *>(buf.data), buf.len}; }

}  // namespace

struct rocksdb_Db_state {
  Database *database;
};

namespace {

template <class Call>
an_term with_open(an_env *env, rocksdb_Db_state *state, Call call) {
  return guarded(env, [&] {
    std::shared_lock hold(state->database->lock);
    if (!state->database->db) throw Failure{"rocksdb.closed", "the database is closed"};
    return call(*state->database->db);
  });
}

// The program did not close it. The VM frees it on a thread that runs tasks, and closing can flush for seconds.
void free_db(void *state) {
  Database *database = static_cast<rocksdb_Db_state *>(state)->database;
  if (!database) return;
  try {
    std::thread([database] { delete database; }).detach();
  } catch (const std::system_error &) {
    delete database;
  }
}

}  // namespace

an_term rocksdb_open(an_env *env, ng_str path) {
  return guarded(env, [&] {
    std::string name(path.data, path.len);
    if (name.find('\0') != name.npos) throw Failure{"rocksdb.invalid", "the path has a NUL"};
    fs::create_directories(name);
    fs::path folder = fs::canonical(name);
    if (lost_current(folder))
      throw Failure{"rocksdb.corrupt", "the database in " + folder.string() + " has no CURRENT file"};
    auto database = std::make_unique<Database>();
    check(rocksdb::DB::Open(options(), folder.string(), &database->db));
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
  return with_open(env, state, [&](rocksdb::DB &db) {
    rocksdb::PinnableSlice value;
    rocksdb::Status status = db.Get(rocksdb::ReadOptions(), db.DefaultColumnFamily(), slice(key), &value);
    if (status.IsNotFound()) return rocksdb_result_optional_Bytes_ok(env, an_none(env));
    check(status);
    return an_ok(env, an_some(env, an_bytes(env, value.data(), value.size())));
  });
}

an_term rocksdb_write(an_env *env, rocksdb_Db_state *state, rocksdb_list_Write writes, bool sync) {
  return with_open(env, state, [&](rocksdb::DB &db) {
    rocksdb::WriteBatch batch;
    rocksdb_Write write;
    int more;
    while ((more = rocksdb_list_Write_next(env, &writes, &write)) > 0) {
      if (write.tag == ROCKSDB_Write_Put)
        check(batch.Put(slice(write.as.Put._0), slice(write.as.Put._1)));
      else
        check(batch.Delete(slice(write.as.Delete._0)));
    }
    if (more < 0) return an_void(env);
    rocksdb::WriteOptions options;
    options.sync = sync;
    check(db.Write(options, &batch));
    return rocksdb_result_Void_ok(env, an_void(env));
  });
}

an_term rocksdb_scan(an_env *env, rocksdb_Db_state *state, ng_buf, rocksdb_optional_Bytes, int64_t) {
  return with_open(env, state, [&](rocksdb::DB &) -> an_term { throw Failure{"rocksdb.failed", "not in the trial"}; });
}

an_term rocksdb_checkpoint(an_env *env, rocksdb_Db_state *state, ng_str) {
  return with_open(env, state, [&](rocksdb::DB &) -> an_term { throw Failure{"rocksdb.failed", "not in the trial"}; });
}

#define ROCKSDB_Db_FREE free_db
ROCKSDB_NATIVE_MODULE(NULL)
