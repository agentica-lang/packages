/* The functions of audio.agc on miniaudio. */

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
#include "../third_party/miniaudio.h"
#if defined(__GNUC__)
#pragma GCC diagnostic pop
#endif

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define AUDIO_NATIVE_IMPLEMENTATION
#define AUDIO_Output_FREE free_output
#define AUDIO_Track_FREE free_track
#include "audio_native.h"

/* Past the end of any file, and an exact integer as a double. */
#define MAX_FRAME 9e15

/* The Output and each of its tracks hold one of `users`, so they can be freed in any order. */
struct player {
  ma_engine engine; /* first: the device callback gets its address */
  ma_context context;
  ma_mutex mixing; /* held by a mix, and by a call that must not run in the middle of one */
  ma_uint32 users;
};

struct audio_Output_state {
  struct player *player;
};

struct track {
  struct player *player;
  ma_sound sound;
  ma_uint64 frames; /* 0 when the file does not say it */
};

struct audio_Track_state {
  struct track *track;
};

/* A sound is resampled when it is read, so its frames are those of the engine. */
static double rate(const struct track *track) { return ma_engine_get_sample_rate(&track->player->engine); }

static void leave(struct player *player) {
  if (ma_atomic_fetch_sub_32(&player->users, 1) != 1) return;
  ma_engine_uninit(&player->engine);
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
  ma_mutex_unlock(&player->mixing);
}

/* The engine starts apart: when its start fails in ma_engine_init, miniaudio frees memory that a thread still uses. */
static ma_result start_on(struct player *player, ma_backend backend) {
  ma_result result = ma_context_init(&backend, 1, NULL, &player->context);
  if (result != MA_SUCCESS) return result;
  ma_engine_config config = ma_engine_config_init();
  config.pContext = &player->context;
  config.dataCallback = mix;
  config.noAutoStart = MA_TRUE;
  result = ma_engine_init(&config, &player->engine);
  if (result == MA_SUCCESS) {
    result = ma_engine_start(&player->engine);
    if (result == MA_SUCCESS) return result;
    ma_engine_uninit(&player->engine);
  }
  ma_context_uninit(&player->context);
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

#ifdef _WIN32
#define NAMED(function) function##_w
typedef wchar_t file_char;
#else
#define NAMED(function) function
typedef char file_char;
#endif

/* The length first, in this thread: a scan of a long MP3 in the thread that feeds the sounds would stop those that
   play, and miniaudio leaks the file of a sound whose length it cannot tell. */
static ma_result open_file(struct track *track, const file_char *path) {
  ma_engine *engine = &track->player->engine;
  ma_decoder decoder;
  ma_decoder_config config = ma_decoder_config_init(ma_format_f32, 0, ma_engine_get_sample_rate(engine));
  ma_result result = NAMED(ma_decoder_init_file)(path, &config, &decoder);
  if (result != MA_SUCCESS) return result;
  result = ma_decoder_get_length_in_pcm_frames(&decoder, &track->frames);
  ma_decoder_uninit(&decoder);
  if (result == MA_NOT_IMPLEMENTED) {
    track->frames = 0;
  } else if (result != MA_SUCCESS) {
    return result;
  }
  const ma_uint32 flags = MA_SOUND_FLAG_STREAM | MA_SOUND_FLAG_UNKNOWN_LENGTH | MA_SOUND_FLAG_NO_PITCH |
                          MA_SOUND_FLAG_NO_SPATIALIZATION;
  return NAMED(ma_sound_init_from_file)(engine, path, flags, NULL, NULL, &track->sound);
}

static ma_result open_track(struct track *track, ng_str path) {
  char *name = malloc(path.len + 1);
  if (name == NULL) return MA_OUT_OF_MEMORY;
  memcpy(name, path.data, path.len);
  name[path.len] = '\0';
#ifdef _WIN32
  int size = MultiByteToWideChar(CP_UTF8, 0, name, -1, NULL, 0);
  wchar_t *wide = size > 0 ? malloc((size_t)size * sizeof *wide) : NULL;
  ma_result result = MA_OUT_OF_MEMORY;
  if (wide != NULL && MultiByteToWideChar(CP_UTF8, 0, name, -1, wide, size) == size) result = open_file(track, wide);
  free(wide);
#else
  ma_result result = open_file(track, name);
#endif
  free(name);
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

/* A sound at its end can still count as started, and then a start does nothing. */
static ma_result start(ma_sound *sound) {
  if (ma_sound_at_end(sound)) ma_sound_stop(sound);
  return ma_sound_start(sound);
}

an_term audio_play(an_env *env, struct audio_Track_state *state) {
  struct player *player = state->track->player;
  /* The device stops by itself when it is unplugged. */
  if (ma_engine_start(&player->engine) != MA_SUCCESS) {
    return fail(env, "audio.no_device", "the sound output stopped and does not start again");
  }
  ma_mutex_lock(&player->mixing);
  ma_result result = start(&state->track->sound);
  ma_mutex_unlock(&player->mixing);
  return result == MA_SUCCESS ? audio_result_Void_ok(env, an_void(env)) : failed(env, result);
}

an_term audio_pause(an_env *env, struct audio_Track_state *state) {
  ma_mutex_lock(&state->track->player->mixing);
  ma_sound_stop(&state->track->sound);
  ma_mutex_unlock(&state->track->player->mixing);
  return an_void(env);
}

an_term audio_seek(an_env *env, struct audio_Track_state *state, double second) {
  if (isnan(second)) return an_void(env);
  struct track *track = state->track;
  double frame = fmin(fmax(second, 0) * rate(track), track->frames > 0 ? (double)track->frames : MAX_FRAME);
  ma_mutex_lock(&track->player->mixing);
  /* The next mix does the seek, after the rewind that a start at the end does at once. */
  ma_result result = ma_sound_seek_to_pcm_frame(&track->sound, (ma_uint64)frame);
  if (result == MA_SUCCESS && ma_sound_at_end(&track->sound)) {
    result = start(&track->sound);
    ma_sound_stop(&track->sound);
  }
  ma_mutex_unlock(&track->player->mixing);
  return result == MA_SUCCESS ? an_void(env) : an_raise(env, ma_result_description(result));
}

an_term audio_volume(an_env *env, struct audio_Track_state *state, double share) {
  if (!isnan(share)) ma_sound_set_volume(&state->track->sound, (float)fmin(fmax(share, 0), 1));
  return an_void(env);
}

an_term audio_length(an_env *env, struct audio_Track_state *state) {
  return an_float(env, (double)state->track->frames / rate(state->track));
}

an_term audio_position(an_env *env, struct audio_Track_state *state) {
  ma_uint64 frame;
  ma_result result = ma_sound_get_cursor_in_pcm_frames(&state->track->sound, &frame);
  if (result != MA_SUCCESS) return an_raise(env, ma_result_description(result));
  return an_float(env, (double)frame / rate(state->track));
}

an_term audio_playing_p(an_env *env, struct audio_Track_state *state) {
  const ma_sound *sound = &state->track->sound;
  return an_bool(env, ma_sound_is_playing(sound) && !ma_sound_at_end(sound));
}

an_term audio_ended_p(an_env *env, struct audio_Track_state *state) {
  return an_bool(env, ma_sound_at_end(&state->track->sound));
}

AUDIO_NATIVE_MODULE(NULL)
