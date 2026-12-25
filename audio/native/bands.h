/* The last sound of a track and its strength in bands. The mix adds to it and any thread reads it, with no lock. */
#ifndef AUDIO_BANDS_H
#define AUDIO_BANDS_H

#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>

#define MAX_WINDOW 8192
#define LOW_HZ 40.0
#define HIGH_HZ 16000.0
#define FLOOR_DB (-60.0)
#define PI 3.14159265358979323846

/* A ring of two windows, so that a reader has the time of one before the mix writes over what it copies. One that is
   slower gets a wrong picture, once. */
struct recent {
  uint32_t window;       /* in frames, a power of two */
  atomic_uint written;   /* frames, modulo 2^32 */
  _Atomic float *frames; /* a left and a right sample each */
};

/* A window lasts 43 ms at 48000 Hz and 46 ms at 44100 Hz, and is about as long at other rates. */
static bool recent_init(struct recent *recent, double rate) {
  recent->window = 256;
  while (recent->window < rate / 24 && recent->window < MAX_WINDOW) recent->window *= 2;
  recent->frames = calloc((size_t)recent->window * 4, sizeof *recent->frames);
  return recent->frames != NULL;
}

static void recent_free(struct recent *recent) { free((void *)recent->frames); }

/* Only the mix calls it. More than two channels become two: the mean of the even and that of the odd ones. */
static void recent_add(struct recent *recent, const float *samples, uint32_t count, uint32_t channels) {
  uint32_t written = atomic_load_explicit(&recent->written, memory_order_relaxed);
  for (uint32_t i = 0; i < count; i++, samples += channels) {
    float sides[2] = {0, 0};
    for (uint32_t c = 0; c < channels; c++) sides[c % 2] += samples[c];
    sides[0] /= (float)((channels + 1) / 2);
    sides[1] = channels == 1 ? sides[0] : sides[1] / (float)(channels / 2);
    _Atomic float *frame = &recent->frames[(written + i) % (recent->window * 2) * 2];
    atomic_store_explicit(&frame[0], sides[0], memory_order_relaxed);
    atomic_store_explicit(&frame[1], sides[1], memory_order_relaxed);
  }
  atomic_store_explicit(&recent->written, written + count, memory_order_release);
}

/* The Fourier transform in place, of a power of two of points. */
static void transform(float *re, float *im, uint32_t size) {
  for (uint32_t i = 1, j = 0; i < size; i++) {
    uint32_t bit = size / 2;
    for (; j & bit; bit /= 2) j ^= bit;
    j ^= bit;
    if (i >= j) continue;
    float r = re[i], m = im[i];
    re[i] = re[j], im[i] = im[j];
    re[j] = r, im[j] = m;
  }
  for (uint32_t half = 1; half < size; half *= 2) {
    for (uint32_t k = 0; k < half; k++) {
      float c = (float)cos(PI * k / half), s = (float)-sin(PI * k / half);
      for (uint32_t a = k; a < size; a += half * 2) {
        uint32_t b = a + half;
        float r = re[b] * c - im[b] * s, m = re[b] * s + im[b] * c;
        re[b] = re[a] - r, im[b] = im[a] - m;
        re[a] += r, im[a] += m;
      }
    }
  }
}

/* The power of the last window at each frequency from 0 to half the sample rate, scaled so that the powers of a sine
   at full scale on both sides add up to 1. Left and right go in as one complex signal, where the powers at k and -k
   add up to those of the two sides: a sound that is opposite in them does not cancel out. */
static void spectrum(struct recent *recent, float *power) {
  float re[MAX_WINDOW], im[MAX_WINDOW];
  uint32_t size = recent->window;
  uint32_t start = atomic_load_explicit(&recent->written, memory_order_acquire) - size;
  for (uint32_t i = 0; i < size; i++) {
    float hann = (float)(0.5 - 0.5 * cos(2 * PI * i / size));
    _Atomic float *frame = &recent->frames[(start + i) % (size * 2) * 2];
    re[i] = hann * atomic_load_explicit(&frame[0], memory_order_relaxed);
    im[i] = hann * atomic_load_explicit(&frame[1], memory_order_relaxed);
  }
  transform(re, im, size);
  float scale = 8.0f / 3 / (float)size / (float)size;
  for (uint32_t k = 0; k <= size / 2; k++) {
    uint32_t mirror = (size - k) % size;
    power[k] = scale * (re[k] * re[k] + im[k] * im[k] + re[mirror] * re[mirror] + im[mirror] * im[mirror]);
  }
}

/* Each band has the power between its two frequencies, where point k of the spectrum spans k - 0.5 to k + 0.5: a low
   band is narrower than a point. */
static void recent_bands(struct recent *recent, double rate, int count, double *levels) {
  float power[MAX_WINDOW / 2 + 1];
  spectrum(recent, power);
  double low = LOW_HZ * recent->window / rate;
  double ratio = pow(HIGH_HZ / LOW_HZ, 1.0 / count);
  for (int band = 0; band < count; band++, low *= ratio) {
    double high = low * ratio, sum = 0;
    for (uint32_t k = (uint32_t)(low + 0.5); k <= recent->window / 2 && k - 0.5 < high; k++) {
      sum += power[k] * (fmin(high, k + 0.5) - fmax(low, k - 0.5));
    }
    levels[band] = fmin(fmax(1 - 10 * log10(sum) / FLOOR_DB, 0), 1); /* 0 for NaN, which a file can hold */
  }
}

#endif
