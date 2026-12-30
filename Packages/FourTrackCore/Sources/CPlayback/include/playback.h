#ifndef PLAYBACK_H
#define PLAYBACK_H

/// The arithmetic behind `PlaybackRemover`, which explains the method. Plain C
/// for speed. Nothing here allocates shared state: a model is only read while
/// several threads work, each with a `pb_work` of its own.

#ifdef __cplusplus
extern "C" {
#endif

/// Samples per frame, and from one frame to the next.
#define PB_FRAME 8192
#define PB_HOP 2048
/// Frames of playback needed before and after the frames being worked on.
#define PB_BEFORE 4
#define PB_AFTER 2
/// Samples the level followers need to settle before the first of those.
#define PB_WARMUP 14400
#define PB_BANDS 5
#define PB_SIZE 11

// MARK: Fourier transform

typedef struct pb_fft pb_fft;
/// `n`: a power of two, at least 16.
pb_fft *pb_fft_create(int n);
void pb_fft_destroy(pb_fft *fft);
/// Real input of n samples to n/2+1 bins. `scratch`: 2n floats.
void pb_fft_forward(const pb_fft *fft, const float *x, float *re, float *im, float *scratch);
/// The exact inverse of `pb_fft_forward`.
void pb_fft_inverse(const pb_fft *fft, const float *re, const float *im, float *x, float *scratch);

// MARK: Model

/// What is known about the way from the speaker to the microphone.
typedef struct pb_model pb_model;
pb_model *pb_model_create(void);
void pb_model_destroy(pb_model *model);
/// How much the model may learn per frequency: 1...PB_SIZE. A short take can't
/// teach it much.
void pb_model_set_size(pb_model *model, int size);

/// Sums of squares of the playback: the middle, then each band. `warmup`
/// samples at the start only settle the filters.
void pb_measure(const float *left, const float *right, int warmup, int count, double sums[1 + PB_BANDS], float *peak);
/// The means of what `pb_measure` added up.
void pb_model_set_levels(pb_model *model, const double means[1 + PB_BANDS]);

// MARK: Work

/// One thread's memory, for up to `max_frames` frames at a time.
typedef struct pb_work pb_work;
pb_work *pb_work_create(int max_frames);
void pb_work_destroy(pb_work *work);

/// Loads `frames` frames.
/// - mic: from one frame before the first to one after the last,
///   (frames + 1) * PB_HOP + PB_FRAME samples.
/// - left, right: PB_WARMUP samples, then from PB_BEFORE frames before the
///   first to PB_AFTER after the last,
///   PB_WARMUP + (frames + PB_BEFORE + PB_AFTER - 1) * PB_HOP + PB_FRAME samples.
void pb_load(pb_work *work, const pb_model *model, const float *mic, const float *left, const float *right, int frames);
/// Only the microphone, for `pb_add_power`.
void pb_load_mic(pb_work *work, const float *mic, int frames);

/// What has been learned so far, added up over the take.
typedef struct pb_sums pb_sums;
pb_sums *pb_sums_create(void);
void pb_sums_destroy(pb_sums *sums);
void pb_sums_clear(pb_sums *sums);
void pb_sums_add(pb_sums *to, const pb_sums *from);

/// Adds the microphone's power per frequency.
void pb_add_power(const pb_work *work, pb_sums *sums);
void pb_model_set_power(pb_model *model, const pb_sums *sums);

/// Adds the loaded frames to the equations for the next, better model.
/// `usable`: one flag per frame, 0 to leave it out.
void pb_learn(pb_work *work, const pb_model *model, const unsigned char *usable, pb_sums *sums);
/// Solves them.
void pb_model_solve(pb_model *model, const pb_sums *sums);

/// The playback heard in the loaded frames, as (frames - 1) * PB_HOP + PB_FRAME
/// samples to add up. It fades in over the first `fade` frames and out over the
/// next `fade`, or doesn't, so stretches that start `fade` frames apart join.
/// `adapts`: first corrects the model for this stretch, or leaves a band
/// alone, whichever explains audio it wasn't fitted to best.
void pb_render(pb_work *work, const pb_model *model, const pb_sums *sums, const unsigned char *usable,
               int adapts, int fade, int fades_in, int fades_out, float *out);

#ifdef __cplusplus
}
#endif
#endif
