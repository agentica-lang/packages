/* The functions of audio.agc on miniaudio. */

/* Without it, the timer of miniaudio on Linux follows the date, which can jump. */
#define _GNU_SOURCE

#if !defined(__has_include)
#error "audio needs GCC or Clang"
#elif !__has_include("../third_party/miniaudio.h")
#error "audio comes with prebuilt libraries: run agentica install. In its repository, run native/prepare.sh"
#endif

#if defined(__GNUC__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#endif
#define MA_API static
#define MINIAUDIO_IMPLEMENTATION
#define MA_NO_ENCODING
#define MA_NO_GENERATION
#define MA_NO_RESOURCE_MANAGER
#include "../third_party/miniaudio.h"
#if defined(__GNUC__)
#pragma GCC diagnostic pop
#endif

#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define AUDIO_NATIVE_IMPLEMENTATION
#define AUDIO_Output_FREE free_output
#define AUDIO_Track_FREE free_track
#include "audio_native.h"
#include "bands.h"

/* Of an MP3, which has no index: 24 bytes each, and one every 3.5 seconds of an hour. */
#define SEEK_POINTS 1024
/* A sound output that takes nothing for this long is gone. */
#define SILENCE_MS 2000
/* 265 days: a header that says more is a lie, and a seek there would take minutes. */
#define MAX_FRAMES ((ma_uint64)1 << 40)
#define MAX_BANDS 64

/* The Output and each of its tracks hold one of `users`, so they can be freed in any order. */
struct player {
  ma_engine engine; /* first: the device callback gets its address */
  ma_context context;
  ma_mutex mixing; /* held by a mix, and by a call that must not run in the middle of one */
  ma_uint32 users;
  ma_timer clock;
  ma_uint32 heard; /* when the last mix or play was, in ms */
};

struct audio_Output_state {
  struct player *player;
};

/* The mix reads the decoder while the sound is started. `calls` keeps play, pause and seek of one track apart, as a
   seek works with the sound stopped and `mixing` free, so that a slow one holds up no other track. */
struct track {
  ma_data_source_base source; /* first: the sound reads the decoder through it, so that `recent` gets a copy */
  struct player *player;
  ma_decoder decoder;
  ma_sound sound; /* its time is the position */
  ma_mutex calls;
  ma_uint32 on; /* played and not paused: a seek does not change it */
  ma_uint64 frames;
  struct recent recent;
};

struct audio_Track_state {
  struct track *track;
};

/* The decoder gives the frames of the engine. */
static double rate(const struct track *track) { return ma_engine_get_sample_rate(&track->player->engine); }

static ma_uint32 now(struct player *player) {
#ifdef __APPLE__
  (void)player; /* there the timer of miniaudio follows the date */
  return (ma_uint32)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000);
#else
  return (ma_uint32)(ma_uint64)(ma_timer_get_time_in_seconds(&player->clock) * 1000);
#endif
}

static void leave(struct player *player) {
  if (ma_atomic_fetch_sub_32(&player->users, 1) != 1) return;
  ma_engine_uninit(&player->engine);
#ifdef _WIN32
  /* miniaudio would undo here, in any thread, the CoInitializeEx of the thread that opened the output. */
  player->context.win32.CoInitializeResult = E_FAIL;
#endif
  ma_context_uninit(&player->context);
  ma_mutex_uninit(&player->mixing);
  free(player);
}

static void free_output(void *state) {
  struct player *player = ((struct audio_Output_state *)state)->player;
  if (player != NULL) leave(player);
}

static void free_track(void *state) {
  struct track *track = ((struct audio_Track_state *)state)->track;
  if (track == NULL) return;
  ma_sound_uninit(&track->sound);
  ma_data_source_uninit(&track->source);
  ma_decoder_uninit(&track->decoder);
  ma_mutex_uninit(&track->calls);
  recent_free(&track->recent);
  leave(track->player);
  free(track);
}

static an_term fail(an_env *env, const char *kind, const char *message) {
  return an_error_kind(env, kind, message, strlen(message), NULL, NULL, 0);
}

static an_term failed(an_env *env, ma_result result) {
  const char *kind = "audio.failed";
  if (result == MA_DOES_NOT_EXIST) kind = "audio.not_found";
  if (result == MA_INVALID_FILE || result == MA_NO_BACKEND || result == MA_IS_DIRECTORY) kind = "audio.not_audio";
  return fail(env, kind, ma_result_description(result));
}

static void mix(ma_device *device, void *out, const void *in, ma_uint32 frames) {
  (void)in;
  struct player *player = device->pUserData;
  ma_mutex_lock(&player->mixing);
  ma_engine_read_pcm_frames(&player->engine, out, frames, NULL);
  ma_atomic_exchange_32(&player->heard, now(player));
  ma_mutex_unlock(&player->mixing);
}

static ma_result start_on(struct player *player, ma_backend backend) {
  ma_result result = ma_context_init(&backend, 1, NULL, &player->context);
  if (result != MA_SUCCESS) return result;
  ma_engine_config config = ma_engine_config_init();
  config.pContext = &player->context;
  config.dataCallback = mix;
  result = ma_engine_init(&config, &player->engine);
  if (result != MA_SUCCESS) ma_context_uninit(&player->context);
  return result;
}

/* miniaudio's own choice ends in the silent backend, which would hide that there is no device. */
static ma_result start_on_system(struct player *player) {
  ma_backend backends[MA_BACKEND_COUNT];
  size_t count;
  ma_result result = ma_get_enabled_backends(backends, MA_BACKEND_COUNT, &count);
  if (result != MA_SUCCESS) return result;
  for (size_t i = 0; i < count; i++) {
    if (backends[i] == ma_backend_null || backends[i] == ma_backend_custom) continue;
    if (start_on(player, backends[i]) == MA_SUCCESS) return MA_SUCCESS;
  }
  return MA_NO_DEVICE;
}

static an_term open_output(an_env *env, bool silent) {
  an_term made;
  struct audio_Output_state *state = audio_Output_new(env, &made);
  if (state == NULL) return made;
  struct player *player = calloc(1, sizeof *player);
  if (player == NULL) return failed(env, MA_OUT_OF_MEMORY);
  player->users = 1;
  ma_timer_init(&player->clock);
  ma_result result = ma_mutex_init(&player->mixing);
  if (result != MA_SUCCESS) {
    free(player);
    return failed(env, result);
  }
  result = silent ? start_on(player, ma_backend_null) : start_on_system(player);
  if (result != MA_SUCCESS) {
    ma_mutex_uninit(&player->mixing);
    free(player);
    if (silent) return failed(env, result);
    return fail(env, "audio.no_device", "the system has no sound output that works");
  }
  state->player = player;
  return audio_result_Output_ok(env, made);
}

an_term audio_open(an_env *env) { return open_output(env, false); }

an_term audio_open_silent(an_env *env) { return open_output(env, true); }

/* The length from the header, or else by a read of the whole file. */
static ma_result measure(struct track *track) {
  ma_result result = ma_decoder_get_length_in_pcm_frames(&track->decoder, &track->frames);
  if (result == MA_SUCCESS && track->frames > MAX_FRAMES) return MA_INVALID_FILE;
  if (result != MA_NOT_IMPLEMENTED && (result != MA_SUCCESS || track->frames > 0)) return result;
  do {
    result = ma_decoder_read_pcm_frames(&track->decoder, NULL, 1 << 16, NULL);
  } while (result == MA_SUCCESS);
  if (result != MA_AT_END) return result;
  result = ma_decoder_get_cursor_in_pcm_frames(&track->decoder, &track->frames);
  return result == MA_SUCCESS ? ma_decoder_seek_to_pcm_frame(&track->decoder, 0) : result;
}

static ma_result source_read(ma_data_source *source, void *out, ma_uint64 count, ma_uint64 *read) {
  struct track *track = source;
  ma_result result = ma_decoder_read_pcm_frames(&track->decoder, out, count, read);
  recent_add(&track->recent, out, (uint32_t)*read, track->decoder.outputChannels);
  return result;
}

static ma_result source_seek(ma_data_source *source, ma_uint64 frame) {
  return ma_decoder_seek_to_pcm_frame(&((struct track *)source)->decoder, frame);
}

static ma_result source_format(ma_data_source *source, ma_format *format, ma_uint32 *channels, ma_uint32 *sample_rate,
                               ma_channel *map, size_t map_cap) {
  return ma_decoder_get_data_format(&((struct track *)source)->decoder, format, channels, sample_rate, map, map_cap);
}

static const ma_data_source_vtable SOURCE = {source_read, source_seek, source_format, NULL, NULL, NULL, 0};

static ma_result open_sound(struct track *track) {
  ma_result result = measure(track);
  if (result != MA_SUCCESS) return result;
  if (!recent_init(&track->recent, rate(track))) return MA_OUT_OF_MEMORY;
  result = ma_mutex_init(&track->calls);
  if (result != MA_SUCCESS) {
    recent_free(&track->recent);
    return result;
  }
  ma_data_source_config config = {&SOURCE};
  ma_data_source_init(&config, &track->source);
  result = ma_sound_init_from_data_source(&track->player->engine, &track->source,
                                          MA_SOUND_FLAG_NO_PITCH | MA_SOUND_FLAG_NO_SPATIALIZATION, NULL,
                                          &track->sound);
  if (result != MA_SUCCESS) {
    ma_data_source_uninit(&track->source);
    ma_mutex_uninit(&track->calls);
    recent_free(&track->recent);
  }
  return result;
}

static ma_result open_track(struct track *track, ng_str path) {
  char *name = malloc(path.len + 1);
  if (name == NULL) return MA_OUT_OF_MEMORY;
  memcpy(name, path.data, path.len);
  name[path.len] = '\0';
  ma_decoder_config config = ma_decoder_config_init(ma_format_f32, 0, (ma_uint32)rate(track));
  config.seekPointCount = SEEK_POINTS;
#ifdef _WIN32
  int size = MultiByteToWideChar(CP_UTF8, 0, name, -1, NULL, 0);
  wchar_t *wide = size > 0 ? malloc((size_t)size * sizeof *wide) : NULL;
  ma_result result = MA_OUT_OF_MEMORY;
  if (wide != NULL && MultiByteToWideChar(CP_UTF8, 0, name, -1, wide, size) == size) {
    result = ma_decoder_init_file_w(wide, &config, &track->decoder);
  }
  free(wide);
#else
  ma_result result = ma_decoder_init_file(name, &config, &track->decoder);
#endif
  free(name);
  if (result != MA_SUCCESS) return result;
  result = open_sound(track);
  if (result != MA_SUCCESS) ma_decoder_uninit(&track->decoder);
  return result;
}

an_term audio_load(an_env *env, struct audio_Output_state *output, ng_str path) {
  if (memchr(path.data, 0, path.len) != NULL) return fail(env, "audio.not_found", "the path has a NUL byte");
  an_term made;
  struct audio_Track_state *state = audio_Track_new(env, &made);
  if (state == NULL) return made;
  struct track *track = calloc(1, sizeof *track);
  if (track == NULL) return failed(env, MA_OUT_OF_MEMORY);
  track->player = output->player;
  ma_result result = open_track(track, path);
  if (result != MA_SUCCESS) {
    free(track);
    return failed(env, result);
  }
  ma_atomic_fetch_add_32(&track->player->users, 1);
  state->track = track;
  return audio_result_Track_ok(env, made);
}

/* Starts the sound, from 0 at its end. There it can still count as started, and then a start does nothing. */
static ma_result start(ma_sound *sound) {
  if (ma_sound_at_end(sound)) {
    ma_sound_stop(sound);
    ma_node_set_time(sound, 0);
  }
  return ma_sound_start(sound);
}

an_term audio_play(an_env *env, struct audio_Track_state *state) {
  struct track *track = state->track;
  struct player *player = track->player;
  /* The device stops by itself when it is unplugged. */
  if (ma_engine_start(&player->engine) != MA_SUCCESS) {
    return fail(env, "audio.no_device", "the sound output stopped and does not start again");
  }
  ma_mutex_lock(&track->calls);
  ma_mutex_lock(&player->mixing);
  ma_result result = start(&track->sound);
  if (result == MA_SUCCESS) {
    ma_atomic_exchange_32(&player->heard, now(player));
    ma_atomic_exchange_32(&track->on, 1);
  }
  ma_mutex_unlock(&player->mixing);
  ma_mutex_unlock(&track->calls);
  return result == MA_SUCCESS ? audio_result_Void_ok(env, an_void(env)) : failed(env, result);
}

an_term audio_pause(an_env *env, struct audio_Track_state *state) {
  struct track *track = state->track;
  ma_mutex_lock(&track->calls);
  ma_mutex_lock(&track->player->mixing);
  ma_atomic_exchange_32(&track->on, 0);
  ma_sound_stop(&track->sound);
  ma_mutex_unlock(&track->player->mixing);
  ma_mutex_unlock(&track->calls);
  return an_void(env);
}

/* The end is aimed at 1 ms early: in a file of another sample rate it can round to a frame that is not there. */
static ma_result aim(struct track *track, ma_uint64 frame) {
  ma_uint64 early = (ma_uint64)rate(track) / 1000;
  if (frame == track->frames && frame > early) frame -= early;
  return ma_decoder_seek_to_pcm_frame(&track->decoder, frame);
}

/* Moves the decoder of a stopped sound, or leaves it where it was. */
static ma_result move(struct track *track, ma_uint64 from, ma_uint64 to) {
  ma_result result = aim(track, to);
  if (result != MA_SUCCESS) {
    to = aim(track, from) == MA_SUCCESS ? from : 0;
    if (to == 0) ma_decoder_seek_to_pcm_frame(&track->decoder, 0);
  }
  track->sound.processingCacheFramesRemaining = 0;
  ma_node_set_time(&track->sound, to);
  return result;
}

an_term audio_seek(an_env *env, struct audio_Track_state *state, double second) {
  struct track *track = state->track;
  if (isnan(second)) return audio_result_Void_ok(env, an_void(env));
  ma_uint64 to = (ma_uint64)fmin(fmax(second, 0) * rate(track), (double)track->frames);
  ma_mutex_lock(&track->calls);
  ma_mutex_lock(&track->player->mixing);
  ma_uint64 from = ma_min(ma_sound_get_time_in_pcm_frames(&track->sound), track->frames);
  if (ma_sound_at_end(&track->sound)) {
    ma_atomic_exchange_32(&track->on, 0);
    ma_atomic_exchange_32(&track->sound.atEnd, 0);
  }
  ma_sound_stop(&track->sound);
  ma_mutex_unlock(&track->player->mixing);
  ma_result result = move(track, from, to);
  if (ma_atomic_load_32(&track->on)) {
    ma_mutex_lock(&track->player->mixing);
    ma_sound_start(&track->sound);
    ma_mutex_unlock(&track->player->mixing);
  }
  ma_mutex_unlock(&track->calls);
  return result == MA_SUCCESS ? audio_result_Void_ok(env, an_void(env)) : failed(env, result);
}

an_term audio_set_volume(an_env *env, struct audio_Track_state *state, double share) {
  if (!isnan(share)) ma_sound_set_volume(&state->track->sound, (float)fmin(fmax(share, 0), 1));
  return an_void(env);
}

an_term audio_length(an_env *env, struct audio_Track_state *state) {
  return an_float(env, (double)state->track->frames / rate(state->track));
}

an_term audio_position(an_env *env, struct audio_Track_state *state) {
  double frame = (double)ma_sound_get_time_in_pcm_frames(&state->track->sound);
  return an_float(env, fmin(frame, (double)state->track->frames) / rate(state->track));
}

/* The state of the device does not tell: it stops for a moment to change, and says started when it is gone. */
static bool playing(struct track *track) {
  struct player *player = track->player;
  bool on = !ma_sound_at_end(&track->sound) && ma_atomic_load_32(&track->on); /* a seek clears `on` first */
  ma_uint32 heard = ma_atomic_load_32(&player->heard);
  return on && now(player) - heard < SILENCE_MS;
}

an_term audio_playing_p(an_env *env, struct audio_Track_state *state) { return an_bool(env, playing(state->track)); }

an_term audio_ended_p(an_env *env, struct audio_Track_state *state) {
  return an_bool(env, ma_sound_at_end(&state->track->sound));
}

an_term audio_bands(an_env *env, struct audio_Track_state *state, int64_t count) {
  if (count < 1 || count > MAX_BANDS) return an_raise(env, "the count of bands must be from 1 to 64");
  double levels[MAX_BANDS] = {0};
  if (playing(state->track)) recent_bands(&state->track->recent, rate(state->track), (int)count, levels);
  audio_list_Float_builder list;
  audio_list_Float_begin(env, &list, (size_t)count);
  for (int i = 0; i < count; i++) audio_list_Float_push(env, &list, levels[i]);
  return audio_list_Float_end(env, &list);
}

AUDIO_NATIVE_MODULE(NULL)
