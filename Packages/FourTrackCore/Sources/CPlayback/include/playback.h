#ifndef PLAYBACK_H
#define PLAYBACK_H

/// The arithmetic behind `PlaybackRemover`, which decides what is done when.
/// Plain C for speed. Nothing here is shared behind the scenes: a plan and a
/// model are only read while several threads work, each with sums of its own.

#ifdef __cplusplus
extern "C" {
#endif

// MARK: Sizes, in samples at 48 kHz

/// A frame, and from one frame to the next. Frame t of a take has its middle at
/// sample t * PB_HOP, so the first and the last one hang over the ends.
#define PB_FRAME 131072
#define PB_HOP 32768
/// PB_FRAME / 2 + 1
#define PB_BINS 65537
/// The way from the speaker to the microphone, as long as a room can be heard.
#define PB_TAPS 16384
/// How far into it the sound is expected to arrive.
#define PB_LEAD 240
/// Playback needed before and after a piece of the take that is worked on.
#define PB_BEFORE 40960
#define PB_AFTER 4096
/// Of that, what the filters and level followers need to settle.
#define PB_WARMUP 20480
#define PB_BANDS 7
/// Delays that are looked for: PB_DELAYS of them from PB_FIRST_DELAY on.
#define PB_FIRST_DELAY (-7440)
#define PB_DELAYS 24480
/// Playback needed before a piece in which it is looked for.
#define PB_SCAN_BEFORE 21135

// MARK: Fourier transform

typedef struct pb_fft pb_fft;
/// `n`: a power of two, at least 16.
pb_fft *pb_fft_create(int n);
void pb_fft_destroy(pb_fft *fft);
/// Real input of n samples to n/2+1 bins. `scratch`: 2n floats.
void pb_fft_forward(const pb_fft *fft, const float *x, float *re, float *im, float *scratch);
/// The exact inverse of `pb_fft_forward`.
void pb_fft_inverse(const pb_fft *fft, const float *re, const float *im, float *x, float *scratch);

// MARK: What stays the same, what is learned, and what is added up

/// Tables. One for everybody.
typedef struct pb_plan pb_plan;
pb_plan *pb_plan_create(void);
void pb_plan_destroy(pb_plan *plan);

/// What is known about the way from the speaker to the microphone.
typedef struct pb_model pb_model;
/// `channels`: 1 if left and right are the same, or 2.
pb_model *pb_model_create(int channels);
void pb_model_destroy(pb_model *model);
/// Forgets everything but the levels. `floor`: power per sample that is always
/// taken to be there besides the playback.
void pb_model_reset(pb_model *model, double floor);
/// From `pb_measure`: the mean level below and above 1500 Hz, then the mean of
/// its logarithm, then the variance of that.
void pb_model_set_levels(pb_model *model, const double levels[6]);
/// The lowest that the speaker plays, in Hz. Below, the playback is filtered
/// out before anything else.
void pb_model_set_lowest(pb_model *model, double hz);
/// Power of the microphone's playback over that of the playback itself.
/// Before anything is learned with PB_EVENLY: what is expected of the path's power.
void pb_model_set_scale(pb_model *model, double scale);
double pb_model_scale(const pb_model *model);
/// 0 if nothing was learned, or it went wrong: then nothing would be taken out.
int pb_has_path(const pb_model *model);

/// What the parts of a take say, added up. One per thread.
typedef struct pb_sums pb_sums;
pb_sums *pb_sums_create(void);
void pb_sums_destroy(pb_sums *sums);
void pb_sums_clear(pb_sums *sums, const pb_model *model);
void pb_sums_add(pb_sums *to, const pb_sums *from);

// MARK: Measuring the playback

#define PB_MEASURED 11
/// Adds up over all pieces of the playback, in two rounds. `left`, `right`:
/// `warmup` samples that only settle the filters, then `count`.
/// - First, with `means` NULL: sums[0...3] = level x power, power, for the
///   half below and the one above 1500 Hz; sums[8], [9]: power of middle and
///   side; sums[10]: the peak.
/// - Then, with the mean level of both halves: sums[4...7] = u x power,
///   u^2 x power for each half, u being the logarithm of level over mean.
void pb_measure(const float *left, const float *right, int warmup, int count, const double *means, double sums[PB_MEASURED]);

// MARK: Moments the microphone missed

/// That many samples of exactly nothing in a row are a gap: a microphone that
/// works always hears some noise.
#define PB_GAP 240
/// Adds the power of `count` samples of the microphone up in `power`. Returns
/// how many of them are missing. `run`: zeros in a row so far, 0 at the start.
int pb_inspect(const float *mic, int count, int *run, double *power);
/// Makes `out` silent where the microphone missed something, or the playback
/// would turn up there. `mic`: from PB_GAP samples before `out` until PB_GAP
/// after it. Returns 0 if anything in `out` isn't a number.
int pb_keep_gaps(const float *mic, int count, float *out);
/// The highest absolute value.
float pb_loudest(const float *x, int count);

// MARK: Is it there, and how late?

/// Correlates `frames` frames of the microphone with the playback at every
/// delay, and adds the result up.
/// - mic, rest: from PB_FRAME / 2 before the first frame's middle `at`,
///   (frames - 1) * PB_HOP + PB_FRAME samples. `rest` is what is left of the
///   microphone without the playback as far as it's known; where that is loud
///   counts little.
/// - left, right: the playback from PB_SCAN_BEFORE samples before that, as many
///   samples and PB_SCAN_BEFORE - PB_FIRST_DELAY more.
/// - usable: of each frame, 0 to leave it out.
/// - damp: how much of the playback is always taken to be left.
/// - cross: 2 x PB_DELAYS. spectrum: PB_BINS. power: of the microphone and the
///   playback where a phone's speaker plays.
void pb_scan(const pb_plan *plan, const pb_model *model, const float *mic, const float *rest,
             const float *left, const float *right, long long at, int frames, const double *usable,
             double damp, double *cross, double *spectrum, double power[2]);

typedef struct {
    int delay;
    /// How much likelier one half of the take became with what the other half
    /// taught (logarithm), and the best that any wrong delay did.
    double evidence, elsewhere;
} pb_found;
/// The most likely delay. `power`: the playback's in the microphone over its own.
pb_found pb_find_delay(const pb_plan *plan, const double *cross, const double *spectrum, double power);
/// The evidence for that delay in a part of what was added up, compared to the
/// most there could be.
double pb_clarity(const pb_plan *plan, const double *cross, const double *spectrum, double power, int delay);
/// How much louder `second` is than `first` in each frame, in dB. Frequencies
/// in which they differ by about as much as is there count most.
/// - first, second: from PB_FRAME / 2 before the first frame's middle,
///   (frames - 1) * PB_HOP + PB_FRAME samples.
void pb_louder(const pb_plan *plan, const pb_model *model, const float *first, const float *second, int frames, double *louder);

// MARK: Learning

enum {
    PB_PATH = 1,    // the way from the speaker to the microphone
    PB_LEVEL = 2,   // how the speaker's sound follows the level
    PB_GAINS = 4,   // the volume over the take
    PB_STEADY = 8,  // whether the playback is one chord that never changes
    PB_STAKE = 16,  // how much of the person could be mistaken for it
    PB_EVENLY = 32, // with PB_PATH: the quietest moments count no more than others
};

/// Learns from the frames own_from ..< own_to of the `frames` that are loaded;
/// the others are context for the gains. `at`: the first frame's middle.
/// - mic: from PB_FRAME / 2 before `at`, (frames - 1) * PB_HOP + PB_FRAME samples.
/// - left, right: from PB_BEFORE before that until PB_AFTER after it.
/// - total: length of the take.
/// - usable: one factor per frame, 0 to leave it out.
/// - audible: 0 for the frames that only the volume is learned from, because
///   the playback may not be heard in them. The same as `usable` for the rest.
/// - what: any of the above, added.
/// - gains: PB_BANDS for each frame of the whole take. The owned ones are written.
void pb_learn(const pb_plan *plan, const pb_model *model, const float *mic, const float *left, const float *right,
              long long at, long long total, int frames, int own_from, int own_to, const double *usable,
              const double *audible, int what, pb_sums *sums, float *gains);

/// First guess of the path's power, after learning PB_PATH from nothing.
/// `ratio`: power of the microphone over that of the playback.
void pb_model_begin(pb_model *model, const pb_sums *sums, double ratio);
/// A better path. `pass`: 0, 1, 2... since the model was reset.
void pb_solve_path(const pb_plan *plan, pb_model *model, const pb_sums *sums, int pass);
void pb_solve_level(pb_model *model, const pb_sums *sums);
/// If the speaker changes its colour with the level, that gets a path of its
/// own from now on.
void pb_model_widen(pb_model *model);
/// Whether the volume moved during the take. If not, gains needn't be learned
/// any more, nor used.
int pb_choose_gains(pb_model *model, const pb_sums *sums);
/// Whether the playback is one held chord and the person holds the same one:
/// nobody could tell them apart. After learning PB_STEADY.
int pb_same_chord(const pb_sums *sums);
/// How much of the person's sound could be mistaken for playback, from 0 to 1:
/// notes that both hold, as far as the path isn't known well enough to tell
/// them apart. 0 if next to the playback hardly anything is there. After
/// learning PB_STAKE.
double pb_at_stake(const pb_sums *sums);

// MARK: Did the phone move?

/// Where one part of the take would pull the path. After learning PB_PATH from
/// it. pull: PB_TAPS for each channel.
void pb_path_pull(const pb_sums *sums, const pb_model *model, float *pull);
/// Whether the parts before some point pull the path one way and those after it
/// another: 0 for no more than chance, 4 for exactly opposite ways.
/// - pulls: of each of the parts, in order.
/// - first: the first tap of each channel to look at.
/// - from: the first part after that point. There are at least two on each side.
double pb_moved(const float *pulls, int parts, int channels, int first, int *from);
/// Where to go over from one result to the other so that the least is left.
typedef struct {
    double sum, least;
    long long at;     // samples from the start
    long long seen;
} pb_change;
/// The same for a single piece, from its start. Where it hardly matters, as
/// between two clicks, the middle.
int pb_middle_of_change(const float *before, const float *after, int count);
/// Looks through the next `count` samples of the two. `change`: all 0 at first.
void pb_changeover(const float *before, const float *after, int count, pb_change *change);

// MARK: Taking it out

/// out: the microphone without the playback, `count` samples from `at`, a
/// multiple of PB_HOP.
/// - mic: the same samples.
/// - left, right: from PB_BEFORE before until PB_AFTER after them.
/// - gains: what `pb_learn` wrote, `knots` frames of it, or NULL.
void pb_render(const pb_plan *plan, const pb_model *model, const float *mic, const float *left, const float *right,
               long long at, int count, long long total, const float *gains, int knots, float *out);

#ifdef __cplusplus
}
#endif
#endif
