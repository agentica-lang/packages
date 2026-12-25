/* The C side of `extern module "audio"` in miniaudio.agc, made by native-gen.
   Do not edit it: change the .agc and make it again. */
#ifndef AUDIO_NATIVE_H
#define AUDIO_NATIVE_H

#include "agentica_native.h"

#if AN_API_MAJOR != 1
#error "audio_native.h needs version 1 of the native API (agentica_native.h)"
#endif
#if AN_API_MINOR < 2
#error "audio_native.h needs version 1.2 or later of the native API (agentica_native.h)"
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* A String or Bytes argument, borrowed for the call: copy it to keep it. String data is UTF-8 with no NUL at its
   end. Every header of this version of native-gen has these two, so one file can include several. */
#ifndef NATIVE_GEN_SLICES_1
#define NATIVE_GEN_SLICES_1
typedef struct {
  const char *data;
  size_t len;
} ng_str;
typedef struct {
  const uint8_t *data;
  size_t len;
} ng_buf;
#endif

/* The rows of the resource table: the TYPE of an_resource_new and an_get_resource. */
enum { AUDIO_RESOURCE_Output = 0, AUDIO_RESOURCE_Track = 1 };

/* Define it, and AUDIO_Output_FREE (a void (*)(void *state), or NULL), before AUDIO_NATIVE_MODULE.
   A parameter of this type is its state. _new makes one, with zeroed state. _get gives the state of a term
   that is an argument of this call, and NULL for any other, one made by _new in the same call included. The
   state is valid until the call returns: do not keep the pointer. */
struct audio_Output_state;
static inline struct audio_Output_state *audio_Output_new(an_env *env, an_term *out) {
  return (struct audio_Output_state *)an_resource_new(env, AUDIO_RESOURCE_Output, out);
}
static inline struct audio_Output_state *audio_Output_get(an_env *env, an_term t) {
  void *state;
  return an_get_resource(env, t, AUDIO_RESOURCE_Output, &state) ? (struct audio_Output_state *)state : NULL;
}

/* Define it, and AUDIO_Track_FREE (a void (*)(void *state), or NULL), before AUDIO_NATIVE_MODULE.
   A parameter of this type is its state. _new makes one, with zeroed state. _get gives the state of a term
   that is an argument of this call, and NULL for any other, one made by _new in the same call included. The
   state is valid until the call returns: do not keep the pointer. */
struct audio_Track_state;
static inline struct audio_Track_state *audio_Track_new(an_env *env, an_term *out) {
  return (struct audio_Track_state *)an_resource_new(env, AUDIO_RESOURCE_Track, out);
}
static inline struct audio_Track_state *audio_Track_get(an_env *env, an_term t) {
  void *state;
  return an_get_resource(env, t, AUDIO_RESOURCE_Track, &state) ? (struct audio_Track_state *)state : NULL;
}

/* The Lists, Maps, Optionals and Results. A List or Map that is read is a cursor: _next gives 1 for an item, 0 at
   the end, and -1 when the item does not decode: the call has then failed with the path of the item in its own
   List or Map (an item of a List or Map read from another has the path from the inner one, `List[Float].1`),
   after `argument N: ` when the cursor came from an argument (`argument` is then N; it is 0 after _open), and
   every later _next gives -1 too, as after a failed _open. A builder makes one: _begin, then _push (_put for a
   Map), then _end. Cursors and builders hold terms: keep them in C locals, for this call only. An Optional or
   Result that is read is a struct, whose value is zero when there is none and whose error is borrowed as a String
   argument is; _get reads one held as a term. One that is made has _some or _ok (an_none and an_error make the
   others). */

an_term audio_result_Output_ok(an_env *env, an_term value);

an_term audio_result_Track_ok(an_env *env, an_term value);

an_term audio_result_Void_ok(an_env *env, an_term value);

typedef struct {
  an_list_builder builder;
} audio_list_Float_builder;
void audio_list_Float_begin(an_env *env, audio_list_Float_builder *b, size_t hint);
void audio_list_Float_push(an_env *env, audio_list_Float_builder *b, double value);
an_term audio_list_Float_end(an_env *env, audio_list_Float_builder *b);

/* Opens the sound output of the system. */
an_term audio_open(an_env *env);

/* An output that plays in real time to nowhere, for tests and machines with no sound. */
an_term audio_open_silent(an_env *env);

/* Loads the file at `path`, paused at its start. The tracks of one output play at once. */
an_term audio_load(an_env *env, struct audio_Output_state *output, ng_str path);

/* Plays from the position, or from the start when the track has ended. */
an_term audio_play(an_env *env, struct audio_Track_state *track);

/* Stops at the position, where `play` goes on. */
an_term audio_pause(an_env *env, struct audio_Track_state *track);

/* Moves to `second`, at most to an end of the track; NaN does nothing. A track that has ended stays paused there. On
   an error the track goes on from where it was. */
an_term audio_seek(an_env *env, struct audio_Track_state *track, double second);

/* Sets the volume, 1.0 at first; NaN does nothing. */
an_term audio_set_volume(an_env *env, struct audio_Track_state *track, double share);

an_term audio_length(an_env *env, struct audio_Track_state *track);

an_term audio_position(an_env *env, struct audio_Track_state *track);

/* Whether it is played, not paused and not at its end. Also false 2 seconds after the output stops taking sound. */
an_term audio_playing_p(an_env *env, struct audio_Track_state *track);

/* Whether it played to its end, until the next `play` or `seek`. */
an_term audio_ended_p(an_env *env, struct audio_Track_state *track);

/* How strong the sound of the track is now, in `count` bands from low to high. */
an_term audio_bands(an_env *env, struct audio_Track_state *track, int64_t count);

#ifdef __cplusplus
}
#endif

#endif

/* Outside the include guard, so a file that included the header before it defined the switch still gets this
   part; its own guard keeps it to one copy. */
#if defined(AUDIO_NATIVE_IMPLEMENTATION) && !defined(AUDIO_NATIVE_IMPLEMENTATION_DONE)
#define AUDIO_NATIVE_IMPLEMENTATION_DONE
/* Declared with C linkage, so a module built as C++ exports it under its C name. */
#ifdef __cplusplus
extern "C" {
#endif
AN_EXPORT const an_module *agentica_native_init(const an_api *api);
#ifdef __cplusplus
}
#endif

an_term audio_result_Output_ok(an_env *env, an_term value) {
  return an_ok(env, value);
}

an_term audio_result_Track_ok(an_env *env, an_term value) {
  return an_ok(env, value);
}

an_term audio_result_Void_ok(an_env *env, an_term value) {
  return an_ok(env, value);
}

void audio_list_Float_begin(an_env *env, audio_list_Float_builder *b, size_t hint) { an_list_begin(env, &b->builder, hint); }

void audio_list_Float_push(an_env *env, audio_list_Float_builder *b, double value) {
  an_list_push(env, &b->builder, an_float(env, value));
}

an_term audio_list_Float_end(an_env *env, audio_list_Float_builder *b) { return an_list_end(env, &b->builder); }

static an_term audio_native_open(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  (void)argv;
  return audio_open(env);
}

static an_term audio_native_open_silent(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  (void)argv;
  return audio_open_silent(env);
}

static an_term audio_native_load(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Output_state *a0 = audio_Output_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  ng_str a1;
  if (!an_get_string(env, argv[1], &a1.data, &a1.len)) return an_badarg(env, 1);
  return audio_load(env, a0, a1);
}

static an_term audio_native_play(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  return audio_play(env, a0);
}

static an_term audio_native_pause(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  return audio_pause(env, a0);
}

static an_term audio_native_seek(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  double a1;
  if (!an_get_float(env, argv[1], &a1)) return an_badarg(env, 1);
  return audio_seek(env, a0, a1);
}

static an_term audio_native_set_volume(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  double a1;
  if (!an_get_float(env, argv[1], &a1)) return an_badarg(env, 1);
  return audio_set_volume(env, a0, a1);
}

static an_term audio_native_length(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  return audio_length(env, a0);
}

static an_term audio_native_position(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  return audio_position(env, a0);
}

static an_term audio_native_playing_p(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  return audio_playing_p(env, a0);
}

static an_term audio_native_ended_p(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  return audio_ended_p(env, a0);
}

static an_term audio_native_bands(an_env *env, int argc, const an_term *argv) {
  (void)argc;
  struct audio_Track_state *a0 = audio_Track_get(env, argv[0]);
  if (!a0) return an_badarg(env, 0);
  int64_t a1;
  if (!an_get_int(env, argv[1], &a1)) return an_badarg(env, 1);
  return audio_bands(env, a0, a1);
}

static const an_function audio_native_functions[] = {
  {"open", "() -> Result[Output]", audio_native_open, AN_DIRTY},
  {"open_silent", "() -> Result[Output]", audio_native_open_silent, AN_DIRTY},
  {"load", "(Output, String) -> Result[Track]", audio_native_load, AN_DIRTY},
  {"play", "(Track) -> Result[Void]", audio_native_play, AN_DIRTY},
  {"pause", "(Track) -> Void", audio_native_pause, AN_DIRTY},
  {"seek", "(Track, Float) -> Result[Void]", audio_native_seek, AN_DIRTY},
  {"set_volume", "(Track, Float) -> Void", audio_native_set_volume, AN_SHORT},
  {"length", "(Track) -> Float", audio_native_length, AN_SHORT},
  {"position", "(Track) -> Float", audio_native_position, AN_SHORT},
  {"playing?", "(Track) -> Bool", audio_native_playing_p, AN_SHORT},
  {"ended?", "(Track) -> Bool", audio_native_ended_p, AN_SHORT},
  {"bands", "(Track, Int) -> List[Float]", audio_native_bands, AN_DIRTY},
};

/* Ends the module's one .c file: the tables and agentica_native_init. LOAD is NULL or a const char *(*)(void)
   that runs once at the first call, and refuses the module with the message it returns. */
#define AUDIO_NATIVE_MODULE(LOAD) \
  static const an_resource_type audio_native_resources[] = { \
    {"Output", sizeof(struct audio_Output_state), AUDIO_Output_FREE}, \
    {"Track", sizeof(struct audio_Track_state), AUDIO_Track_FREE}, \
  }; \
  AN_MODULE_TABLES("audio", audio_native_functions, 12, NULL, 0, audio_native_resources, 2, LOAD)
#endif
