#include "playback.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

// What is taken out of the microphone is only ever an estimate of the playback,
// never whatever happens to sound at the same time. The estimate is what was
// sent to the speaker, put through one long filter: the path, the same over the
// whole take, or over the part of it before or after the phone was moved. On
// top of that the speaker's gain may follow the level of the playback, and the
// volume may move over the take.
//
// The path is learned in long frames. Each bin of each frame counts by one over
// what is left there without the playback, so a note that is held counts once,
// not all the time, and where the person plays loudly little is learned. How
// long the path is and how it fades is learned from the take too, which keeps
// it from explaining what the person played.

#define PI 3.14159265358979323846
#define RATE 48000.0

// MARK: Sizes

enum {
    /// Two taps of a path are never further apart than PB_TAPS, so everything
    /// about how they depend on each other fits in twice that.
    PATH_BLOCK = 2 * PB_TAPS,
    PATH_BINS = PATH_BLOCK / 2 + 1,
    /// For filtering and correlating long signals.
    BLOCK = 65536,
    BLOCK_BINS = BLOCK / 2 + 1,
    /// Frames of 85 ms, in which gains are applied.
    SHORT = 4096,
    SHORT_BINS = SHORT / 2 + 1,
    SHORT_HOP = SHORT / 4,

    /// Bins of a whole frame that are used, from 100 Hz to 18 kHz. A phone's
    /// speaker gives little below, and hardly anybody hears what is above,
    /// where learning only adds mistakes to the rest.
    LOWEST_BIN = 273,
    BINS = 49152,
    /// Bins of a whole frame at these frequencies.
    BIN_300 = 820,
    BIN_600 = 1639,
    BIN_6000 = 16384,
    BIN_8000 = 21845,

    /// Each has a path of its own: the middle, the side and, for a speaker that
    /// changes its colour with the level, the middle times the level below and
    /// the one above 1500 Hz.
    MOST_INPUTS = 4,
    MOST_CHANNELS = 2,
    LEVEL_INPUTS = 2,
    MOST_PAIRS = MOST_INPUTS * (MOST_INPUTS + 1) / 2,

    /// What the speaker's gain can follow: the logarithm of the level below
    /// 1500 Hz, its square, and the same above.
    FEATURES = 4,
    FOLLOWS = FEATURES * PB_BANDS,

    /// The volume is known at the middle of each frame, with straight lines
    /// between. So many of these reach into a frame, to each side and in all.
    KNOTS_ASIDE = PB_FRAME / 2 / PB_HOP,
    KNOTS_INSIDE = 2 * KNOTS_ASIDE + 1,
    /// Frames this far apart share nothing.
    FRAMES_APART = PB_FRAME / PB_HOP,

    /// The microphone gave nothing if it is zero this long: 5 ms.
    GAP = 240,
};

/// Middle frequencies of the bands that gains are learned for, in Hz. Between
/// two of them a gain is a straight line.
static const double band_centres[PB_BANDS] = {350, 600, 1000, 1700, 2900, 5000, 9000};

// MARK: What is assumed

/// Hz. The playback is measured from here on, before it is known how low the
/// speaker plays.
#define MEASURED_FROM 150
/// Hz. The level is followed below and above this.
#define LEVEL_SPLIT 1500
/// Seconds in which the level goes up and down.
#define LEVEL_ATTACK 0.001
#define LEVEL_RELEASE 0.1
/// Samples (2 ms) that the level is read early: a speaker's limiter turns down
/// before a peak comes, and the level here only goes up once it is there.
#define LEVEL_AHEAD 96
/// Below this part of its mean the level counts as silence.
#define LEVEL_LEAST 0.03

/// Frames overlap by 75 %, so everything is seen this many times.
#define OVERLAP 4.0
/// Neighbouring bins of a note share their error, so this many count as one
/// when gains are learned.
#define TIED_BINS 8.0

/// At least so much of the playback is always taken to be left where it sounds:
/// this many times what is found to be left, within these limits, and at first
/// SHARE_AT_FIRST. Without it, weighing by what is left could lock onto a note
/// that the person plays too: the better it is explained the more it counts.
#define SHARE_MARGIN 3.0
#define SHARE_LEAST 1e-3
#define SHARE_MOST 1.0
#define SHARE_AT_FIRST 1e-2

/// Samples in which direct sound dies down: inside the phone that takes a
/// fraction of a millisecond.
#define CASE_FADE 8.0
/// The same for the taps before the arrival, at first and once that is known.
#define RISE_AT_FIRST 24
#define RISE 6
/// The room, in dB over the direct sound, begins after this many samples and
/// fades by 60 dB in this many seconds.
#define ROOM_LEVEL (-18)
#define ROOM_START 20
#define ROOM_FADE 0.4
/// The side reaches the microphone with this part of the middle's power, and
/// the change of colour with the level with this part of it.
#define SIDE_POWER 0.25
#define LEVEL_POWER 0.3

/// The level of a group of taps is only as far from the path's as the taps that
/// the take really decides can prove: that many over themselves plus DOUBT, and
/// never more than SWING dB. A few taps can't move a level.
#define DOUBT 20
#define SWING 18
/// With fewer taps than about this decided, the power of the whole group counts
/// rather than that of the decided ones.
#define FEW_TAPS 30
/// Taps that the path's level so far counts for, and the most that one group does.
#define LEVEL_TAPS 5
#define MOST_GROUP_TAPS 60

/// How close to the best path is close enough, and the steps it may take.
#define PATH_PRECISION 1e-3
#define DRAW_PRECISION 1e-2
enum { MOST_STEPS = 40 };

/// The colour changes with the level if the gain does by more than this mean
/// square. Speakers with a limiter gave 0.022 to 0.07, others less than 0.004.
#define CHANGES_COLOUR 0.015
/// Seconds over which the volume stays about the same.
#define VOLUME_MEMORY 5
/// The volume moved if that makes every frame likelier by this much (logarithm).
/// Real changes gave more than 110, everything else at most 5.
#define VOLUME_MOVES 7.0

/// The playback is one held chord if a frame looks this much like the next one
/// that shares nothing with it, and the person holds the same one if this part
/// of the playback isn't gone. Held pads gave 0.96 and 13 %, singing over a pad
/// less than 1.3 %.
#define STEADY_LIKENESS 0.85
#define STEADY_REST 0.05

// MARK: Memory

static void *zeroed(size_t count, size_t size) {
    void *memory = calloc(count, size);
    if (!memory) abort();
    return memory;
}

static float *floats(size_t count) {
    return zeroed(count, sizeof(float));
}

static double *doubles(size_t count) {
    return zeroed(count, sizeof(double));
}

static double clamp(double x, double low, double high) {
    return x < low ? low : x > high ? high : x;
}

// MARK: Fourier transform

struct pb_fft {
    int size, half;
    float *half_re, *half_im;   // exp(-2 pi i k / half)
    float *size_re, *size_im;   // exp(-2 pi i k / size)
    float *first;               // the first stage's three factors, each in a row
};

pb_fft *pb_fft_create(int n) {
    pb_fft *fft = zeroed(1, sizeof *fft);
    int half = n / 2;
    fft->size = n;
    fft->half = half;
    fft->half_re = floats(half);
    fft->half_im = floats(half);
    fft->size_re = floats(half);
    fft->size_im = floats(half);
    for (int k = 0; k < half; k++) {
        fft->half_re[k] = (float)cos(-2 * PI * k / half);
        fft->half_im[k] = (float)sin(-2 * PI * k / half);
        fft->size_re[k] = (float)cos(-2 * PI * k / n);
        fft->size_im[k] = (float)sin(-2 * PI * k / n);
    }
    int quarter = half / 4;
    fft->first = floats(6 * (size_t)quarter);
    for (int factor = 0; factor < 3; factor++) {
        float *re = fft->first + 2 * factor * quarter;
        float *im = re + quarter;
        for (int p = 0; p < quarter; p++) {
            re[p] = fft->half_re[(factor + 1) * p];
            im[p] = fft->half_im[(factor + 1) * p];
        }
    }
    return fft;
}

void pb_fft_destroy(pb_fft *fft) {
    free(fft->half_re);
    free(fft->half_im);
    free(fft->size_re);
    free(fft->size_im);
    free(fft->first);
    free(fft);
}

/// Radix 4, one butterfly after the other.
static void first_stage(const pb_fft *fft, const float *restrict xr, const float *restrict xi,
                        float *restrict yr, float *restrict yi) {
    int m = fft->half / 4;
    const float *restrict w1r = fft->first, *restrict w1i = w1r + m;
    const float *restrict w2r = w1i + m, *restrict w2i = w2r + m;
    const float *restrict w3r = w2i + m, *restrict w3i = w3r + m;
    const float *restrict r0 = xr, *restrict r1 = r0 + m, *restrict r2 = r1 + m, *restrict r3 = r2 + m;
    const float *restrict i0 = xi, *restrict i1 = i0 + m, *restrict i2 = i1 + m, *restrict i3 = i2 + m;
    for (int p = 0; p < m; p++) {
        float even_r = r0[p] + r2[p], even_i = i0[p] + i2[p];
        float over_r = r0[p] - r2[p], over_i = i0[p] - i2[p];
        float odd_r = r1[p] + r3[p], odd_i = i1[p] + i3[p];
        float turn_r = r1[p] - r3[p], turn_i = i1[p] - i3[p];
        float a1r = over_r + turn_i, a1i = over_i - turn_r;
        float a2r = even_r - odd_r, a2i = even_i - odd_i;
        float a3r = over_r - turn_i, a3i = over_i + turn_r;
        yr[4 * p] = even_r + odd_r;
        yr[4 * p + 1] = a1r * w1r[p] - a1i * w1i[p];
        yr[4 * p + 2] = a2r * w2r[p] - a2i * w2i[p];
        yr[4 * p + 3] = a3r * w3r[p] - a3i * w3i[p];
        yi[4 * p] = even_i + odd_i;
        yi[4 * p + 1] = a1r * w1i[p] + a1i * w1r[p];
        yi[4 * p + 2] = a2r * w2i[p] + a2i * w2r[p];
        yi[4 * p + 3] = a3r * w3i[p] + a3i * w3r[p];
    }
}

/// Radix 4 on `stride` transforms at once. `m`: a quarter of what is left of
/// their length.
static void middle_stage(const pb_fft *fft, int m, int stride, const float *restrict xr, const float *restrict xi,
                         float *restrict yr, float *restrict yi) {
    for (int p = 0; p < m; p++) {
        int turn = p * stride;
        float w1r = fft->half_re[turn], w1i = fft->half_im[turn];
        float w2r = fft->half_re[2 * turn], w2i = fft->half_im[2 * turn];
        float w3r = fft->half_re[3 * turn], w3i = fft->half_im[3 * turn];
        const float *restrict r0 = xr + stride * p, *restrict r1 = r0 + stride * m;
        const float *restrict r2 = r1 + stride * m, *restrict r3 = r2 + stride * m;
        const float *restrict i0 = xi + stride * p, *restrict i1 = i0 + stride * m;
        const float *restrict i2 = i1 + stride * m, *restrict i3 = i2 + stride * m;
        float *restrict o0 = yr + 4 * stride * p, *restrict o1 = o0 + stride;
        float *restrict o2 = o1 + stride, *restrict o3 = o2 + stride;
        float *restrict q0 = yi + 4 * stride * p, *restrict q1 = q0 + stride;
        float *restrict q2 = q1 + stride, *restrict q3 = q2 + stride;
        for (int q = 0; q < stride; q++) {
            float even_r = r0[q] + r2[q], even_i = i0[q] + i2[q];
            float over_r = r0[q] - r2[q], over_i = i0[q] - i2[q];
            float odd_r = r1[q] + r3[q], odd_i = i1[q] + i3[q];
            float turn_r = r1[q] - r3[q], turn_i = i1[q] - i3[q];
            float a1r = over_r + turn_i, a1i = over_i - turn_r;
            float a2r = even_r - odd_r, a2i = even_i - odd_i;
            float a3r = over_r - turn_i, a3i = over_i + turn_r;
            o0[q] = even_r + odd_r;
            q0[q] = even_i + odd_i;
            o1[q] = a1r * w1r - a1i * w1i;
            q1[q] = a1r * w1i + a1i * w1r;
            o2[q] = a2r * w2r - a2i * w2i;
            q2[q] = a2r * w2i + a2i * w2r;
            o3[q] = a3r * w3r - a3i * w3i;
            q3[q] = a3r * w3i + a3i * w3r;
        }
    }
}

/// Radix 2, for what radix 4 leaves of an odd power of two.
static void last_stage(int stride, const float *restrict xr, const float *restrict xi,
                       float *restrict yr, float *restrict yi) {
    for (int q = 0; q < stride; q++) {
        float r0 = xr[q], i0 = xi[q];
        float r1 = xr[q + stride], i1 = xi[q + stride];
        yr[q] = r0 + r1;
        yi[q] = i0 + i1;
        yr[q + stride] = r0 - r1;
        yi[q + stride] = i0 - i1;
    }
}

static void swap(float **a, float **b) {
    float *kept = *a;
    *a = *b;
    *b = kept;
}

/// Complex transform of length `half` (Stockham) from `x` to `y`, which may
/// change places on the way: the result is in what `y` is afterwards. The input
/// is overwritten.
static void complex_forward(const pb_fft *fft, float **xr, float **xi, float **yr, float **yi) {
    first_stage(fft, *xr, *xi, *yr, *yi);
    int length = fft->half / 4, stride = 4;
    while (length > 1) {
        swap(xr, yr);
        swap(xi, yi);
        int radix = length % 4 == 0 ? 4 : 2;
        if (radix == 4) {
            middle_stage(fft, length / 4, stride, *xr, *xi, *yr, *yi);
        } else {
            last_stage(stride, *xr, *xi, *yr, *yi);
        }
        length /= radix;
        stride *= radix;
    }
}

void pb_fft_forward(const pb_fft *fft, const float *x, float *re, float *im, float *scratch) {
    int m = fft->half;
    float *from_r = scratch, *from_i = from_r + m;
    float *ar = from_i + m, *ai = ar + m;
    // Even samples as the real part, odd ones as the imaginary part.
    for (int k = 0; k < m; k++) {
        from_r[k] = x[2 * k];
        from_i[k] = x[2 * k + 1];
    }
    complex_forward(fft, &from_r, &from_i, &ar, &ai);
    re[0] = ar[0] + ai[0];
    im[0] = 0;
    re[m] = ar[0] - ai[0];
    im[m] = 0;
    for (int k = 1; k < m; k++) {
        float even_r = 0.5f * (ar[k] + ar[m - k]), even_i = 0.5f * (ai[k] - ai[m - k]);
        float odd_r = 0.5f * (ai[k] + ai[m - k]), odd_i = 0.5f * (ar[m - k] - ar[k]);
        re[k] = even_r + odd_r * fft->size_re[k] - odd_i * fft->size_im[k];
        im[k] = even_i + odd_r * fft->size_im[k] + odd_i * fft->size_re[k];
    }
}

void pb_fft_inverse(const pb_fft *fft, const float *re, const float *im, float *x, float *scratch) {
    int m = fft->half;
    float *from_r = scratch, *from_i = from_r + m;
    float *ar = from_i + m, *ai = ar + m;
    for (int k = 0; k < m; k++) {
        float even_r = 0.5f * (re[k] + re[m - k]), even_i = 0.5f * (im[k] - im[m - k]);
        float diff_r = 0.5f * (re[k] - re[m - k]), diff_i = 0.5f * (im[k] + im[m - k]);
        float odd_r = diff_r * fft->size_re[k] + diff_i * fft->size_im[k];
        float odd_i = diff_i * fft->size_re[k] - diff_r * fft->size_im[k];
        // Conjugated, so the forward transform does the inverse.
        from_r[k] = even_r - odd_i;
        from_i[k] = -(even_i + odd_r);
    }
    complex_forward(fft, &from_r, &from_i, &ar, &ai);
    float scale = 1.0f / m;
    for (int k = 0; k < m; k++) {
        x[2 * k] = ar[k] * scale;
        x[2 * k + 1] = -ai[k] * scale;
    }
}

// MARK: Spectra

/// One spectrum, or several one after the other.
typedef struct {
    float *re, *im;
} spectra;

static spectra spectra_create(size_t count, size_t bins) {
    return (spectra){floats(count * bins), floats(count * bins)};
}

static void spectra_free(spectra s) {
    free(s.re);
    free(s.im);
}

static void spectra_clear(spectra s, int bins) {
    memset(s.re, 0, sizeof(float) * bins);
    memset(s.im, 0, sizeof(float) * bins);
}

/// Of several, the one at `index`.
static spectra nth(spectra s, int index, int bins) {
    size_t offset = (size_t)index * bins;
    return (spectra){s.re + offset, s.im + offset};
}

/// sum += a b
static void add_product(spectra sum, spectra a, spectra b, int bins) {
    const float *restrict ar = a.re, *restrict ai = a.im;
    const float *restrict br = b.re, *restrict bi = b.im;
    float *restrict re = sum.re, *restrict im = sum.im;
    for (int f = 0; f < bins; f++) {
        re[f] += ar[f] * br[f] - ai[f] * bi[f];
        im[f] += ar[f] * bi[f] + ai[f] * br[f];
    }
}

/// sum += conj(a) b
static void add_correlation(spectra sum, spectra a, spectra b, int bins) {
    const float *restrict ar = a.re, *restrict ai = a.im;
    const float *restrict br = b.re, *restrict bi = b.im;
    float *restrict re = sum.re, *restrict im = sum.im;
    for (int f = 0; f < bins; f++) {
        re[f] += ar[f] * br[f] + ai[f] * bi[f];
        im[f] += ar[f] * bi[f] - ai[f] * br[f];
    }
}

/// Spectrum of `lead` zeros, `count` samples and zeros for the rest.
/// `block`: as long as the transform. `scratch`: twice that.
static void block_spectrum(const pb_fft *fft, const float *x, int lead, int count,
                           float *block, float *scratch, spectra to) {
    memset(block, 0, sizeof(float) * fft->size);
    memcpy(block + lead, x, sizeof(float) * count);
    pb_fft_forward(fft, block, to.re, to.im, scratch);
}

// MARK: Sums and small matrices

// Long sums are added up in lanes, so that every compiler adds in the same order
// and still can use vectors.
enum { LANES = 8, MOMENT_LANES = 16 };

static double lanes_total(const double lane[LANES]) {
    return lane[0] + lane[1] + lane[2] + lane[3] + lane[4] + lane[5] + lane[6] + lane[7];
}

static double dot(const double *a, const double *b, int n) {
    double lane[LANES] = {0};
    int i = 0;
    for (; i + LANES <= n; i += LANES) {
        for (int k = 0; k < LANES; k++) lane[k] += a[i + k] * b[i + k];
    }
    for (; i < n; i++) lane[0] += a[i] * b[i];
    return lanes_total(lane);
}

static double dot_floats(const float *a, const float *b, int n) {
    double lane[LANES] = {0};
    int i = 0;
    for (; i + LANES <= n; i += LANES) {
        for (int k = 0; k < LANES; k++) lane[k] += (double)a[i + k] * b[i + k];
    }
    for (; i < n; i++) lane[0] += (double)a[i] * b[i];
    return lanes_total(lane);
}

/// Replaces the lower half of a symmetric n x n matrix by its factor.
/// `least`: the smallest pivot. Returns how many had to be raised to that.
static int cholesky(int n, double *matrix, double least) {
    int raised = 0;
    for (int j = 0; j < n; j++) {
        double *row = matrix + (size_t)j * n;
        for (int k = 0; k < j; k++) {
            const double *above = matrix + (size_t)k * n;
            double sum = dot(row, above, k);
            row[k] = (row[k] - sum) / above[k];
        }
        double sum = dot(row, row, j);
        double pivot = row[j] - sum;
        int is_fine = pivot > least;
        row[j] = sqrt(is_fine ? pivot : least);
        raised += !is_fine;
    }
    return raised;
}

/// Solves factor x = x.
static void solve_lower(int n, const double *factor, double *x) {
    for (int j = 0; j < n; j++) {
        const double *row = factor + (size_t)j * n;
        double sum = dot(row, x, j);
        x[j] = (x[j] - sum) / row[j];
    }
}

/// Solves transposed(factor) x = x.
static void solve_upper(int n, const double *factor, double *x) {
    for (int j = n - 1; j >= 0; j--) {
        const double *row = factor + (size_t)j * n;
        double solved = x[j] / row[j];
        x[j] = solved;
        for (int k = 0; k < j; k++) x[k] -= row[k] * solved;
    }
}

/// Inverse of an n x n matrix, which is overwritten.
static void invert(int n, double *restrict matrix, double *restrict inverse) {
    for (int i = 0; i < n; i++) {
        for (int j = 0; j < n; j++) inverse[i * n + j] = i == j;
    }
    for (int k = 0; k < n; k++) {
        double scale = 1 / matrix[k * n + k];
        for (int j = 0; j < n; j++) {
            matrix[k * n + j] *= scale;
            inverse[k * n + j] *= scale;
        }
        for (int i = 0; i < n; i++) {
            if (i == k) continue;
            double factor = matrix[i * n + k];
            for (int j = 0; j < n; j++) {
                matrix[i * n + j] -= factor * matrix[k * n + j];
                inverse[i * n + j] -= factor * inverse[k * n + j];
            }
        }
    }
}

// MARK: What stays the same

/// Bin f belongs to band[f] and the next one: 1 - upper[f] and upper[f] of it.
typedef struct {
    unsigned char *band;
    float *upper;
} band_map;

struct pb_plan {
    pb_fft *frame, *path, *block, *brief;   // of PB_FRAME, PATH_BLOCK, BLOCK, SHORT samples
    float *window;                          // for whole frames: the fourth power of a sine
    double window_power;
    float *hann;                            // for short frames that overlap by 75 %, used twice
    float *arc;                             // the same for 50 %
    band_map bands, short_bands;            // for whole and for short frames
    /// First bin of a whole frame in each band, and the last band's end.
    int band_start[PB_BANDS];
};

static band_map band_map_create(int bins, int size) {
    band_map map = {zeroed(bins, 1), floats(bins)};
    for (int f = 0; f < bins; f++) {
        double hz = f * RATE / size;
        int b = 0;
        while (b < PB_BANDS - 2 && hz > band_centres[b + 1]) b++;
        double low = log(band_centres[b]);
        double upper = (log(hz > 1 ? hz : 1) - low) / (log(band_centres[b + 1]) - low);
        map.band[f] = (unsigned char)b;
        map.upper[f] = (float)clamp(upper, 0, 1);
    }
    return map;
}

static void band_map_free(band_map map) {
    free(map.band);
    free(map.upper);
}

pb_plan *pb_plan_create(void) {
    pb_plan *plan = zeroed(1, sizeof *plan);
    plan->frame = pb_fft_create(PB_FRAME);
    plan->path = pb_fft_create(PATH_BLOCK);
    plan->block = pb_fft_create(BLOCK);
    plan->brief = pb_fft_create(SHORT);
    plan->window = floats(PB_FRAME);
    for (int k = 0; k < PB_FRAME; k++) {
        double s = sin(PI * (k + 0.5) / PB_FRAME);
        plan->window[k] = (float)(s * s * s * s);
        plan->window_power += plan->window[k] * plan->window[k];
    }
    plan->hann = floats(SHORT);
    plan->arc = floats(SHORT);
    for (int k = 0; k < SHORT; k++) {
        plan->hann[k] = (float)((0.5 - 0.5 * cos(2 * PI * k / SHORT)) / sqrt(1.5));
        plan->arc[k] = (float)sin(PI * (k + 0.5) / SHORT);
    }
    plan->bands = band_map_create(PB_BINS, PB_FRAME);
    plan->short_bands = band_map_create(SHORT_BINS, SHORT);
    int f = LOWEST_BIN;
    for (int b = 0; b < PB_BANDS; b++) {
        plan->band_start[b] = f;
        while (f < BINS && plan->bands.band[f] == b) f++;
    }
    return plan;
}

void pb_plan_destroy(pb_plan *plan) {
    pb_fft_destroy(plan->frame);
    pb_fft_destroy(plan->path);
    pb_fft_destroy(plan->block);
    pb_fft_destroy(plan->brief);
    free(plan->window);
    free(plan->hann);
    free(plan->arc);
    band_map_free(plan->bands);
    band_map_free(plan->short_bands);
    free(plan);
}

// MARK: What is learned

struct pb_model {
    int channels;
    int level_inputs;           // LEVEL_INPUTS once the speaker is known to change its colour
    double floor;               // power per sample that is always there
    double lowest;              // Hz: below this the speaker plays less and less
    // The level of the playback, below and above LEVEL_SPLIT.
    double level_mean[2];
    double log_mean[2];         // of the logarithm of level over mean
    double log_variance[2];
    // The path, PB_TAPS for each input.
    double path[MOST_INPUTS * PB_TAPS];
    double draw[MOST_INPUTS * PB_TAPS];     // how far off it may be: one example, drawn at random
    double expected[MOST_INPUTS * PB_TAPS]; // power that each tap is expected to have
    int arrival;                // the tap with the direct sound
    double scale;               // power of the whole path
    double share[PB_BANDS];     // of the playback that is always taken to be left
    // How the speaker's gain follows the level, and how much each feature is expected to do.
    double follow[FEATURES][PB_BANDS];
    double follow_variance[FEATURES];
    int volume_prior;           // how much the volume is expected to move: one of the PRIORS
};

/// The guesses that are compared of how much the volume moves: 5 for all bands
/// together, each with 5 for every band alone. The first is next to nothing.
enum { PRIORS = 25, PRIOR_AT_FIRST = 12 };

/// Forgets how the speaker follows the level, and expects a little.
static void forget_follow(pb_model *model) {
    memset(model->follow, 0, sizeof model->follow);
    for (int j = 0; j < FEATURES; j++) model->follow_variance[j] = 1e-2;
}

pb_model *pb_model_create(int channels) {
    pb_model *model = zeroed(1, sizeof *model);
    model->channels = channels;
    model->lowest = MEASURED_FROM;
    model->arrival = PB_LEAD;
    model->volume_prior = PRIOR_AT_FIRST;
    forget_follow(model);
    return model;
}

void pb_model_destroy(pb_model *model) {
    free(model);
}

void pb_model_reset(pb_model *model, double floor) {
    model->floor = floor;
    model->level_inputs = 0;
    model->arrival = PB_LEAD;
    model->volume_prior = PRIOR_AT_FIRST;
    memset(model->path, 0, sizeof model->path);
    memset(model->draw, 0, sizeof model->draw);
    for (int b = 0; b < PB_BANDS; b++) model->share[b] = SHARE_AT_FIRST;
    forget_follow(model);
}

void pb_model_set_levels(pb_model *model, const double levels[6]) {
    for (int k = 0; k < 2; k++) {
        model->level_mean[k] = levels[k];
        model->log_mean[k] = levels[2 + k];
        model->log_variance[k] = levels[4 + k];
    }
}

void pb_model_set_lowest(pb_model *model, double hz) {
    model->lowest = hz;
}

void pb_model_set_scale(pb_model *model, double scale) {
    model->scale = scale;
}

double pb_model_scale(const pb_model *model) {
    return model->scale;
}

static int model_inputs(const pb_model *model) {
    return model->channels + model->level_inputs;
}

int pb_has_path(const pb_model *model) {
    double sum = 0;
    for (int k = 0; k < model_inputs(model) * PB_TAPS; k++) sum += fabs(model->path[k]);
    return isfinite(sum) && sum > 0;
}

/// What is always there besides the playback, in a bin of a whole frame.
static float floor_in_bin(const pb_plan *plan, const pb_model *model) {
    return (float)(model->floor * plan->window_power);
}

// MARK: What is added up

struct pb_sums {
    int inputs;
    // For the path.
    double frames;                                  // that it was learned from
    double products[MOST_PAIRS][PB_BINS][2];        // of each pair of inputs, weighed: real and imaginary
    double pull[MOST_INPUTS * PB_TAPS];             // what each tap would still explain
    // How much is left where the playback sounds: the logarithm and its weight.
    double rest_log[PB_BANDS], rest_weight[PB_BANDS];
    // For how the speaker follows the level: normal equations. Of the blocks for
    // two features only the lower ones.
    double follow_matrix[FOLLOWS * FOLLOWS];
    double follow_target[FOLLOWS];
    double evidence[PRIORS];                        // for each guess of how much the volume moves
    double volume_frames;                           // frames that it's from
    // For a chord that is held: each frame of the playback with a later one, real
    // and imaginary, and the power of both. Then the power of all of it, and of
    // the part that is not gone.
    double steady[BIN_8000][4];
    double steady_power, steady_rest;
    // For what is at stake, the power in each bin: of what is left, of what the
    // playback would do if the path was as far off as it may be, and of what the
    // microphone got of the playback.
    double rest_power[BINS], error_power[BINS], heard_power[BINS];
};

pb_sums *pb_sums_create(void) {
    return zeroed(1, sizeof(pb_sums));
}

void pb_sums_destroy(pb_sums *sums) {
    free(sums);
}

void pb_sums_clear(pb_sums *sums, const pb_model *model) {
    memset(sums, 0, sizeof *sums);
    sums->inputs = model_inputs(model);
}

static void add_all(double *to, const double *from, size_t count) {
    for (size_t k = 0; k < count; k++) to[k] += from[k];
}

void pb_sums_add(pb_sums *to, const pb_sums *from) {
    to->frames += from->frames;
    add_all(&to->products[0][0][0], &from->products[0][0][0], (size_t)MOST_PAIRS * PB_BINS * 2);
    add_all(to->pull, from->pull, MOST_INPUTS * PB_TAPS);
    add_all(to->rest_log, from->rest_log, PB_BANDS);
    add_all(to->rest_weight, from->rest_weight, PB_BANDS);
    add_all(to->follow_matrix, from->follow_matrix, FOLLOWS * FOLLOWS);
    add_all(to->follow_target, from->follow_target, FOLLOWS);
    add_all(to->evidence, from->evidence, PRIORS);
    to->volume_frames += from->volume_frames;
    add_all(&to->steady[0][0], &from->steady[0][0], (size_t)BIN_8000 * 4);
    to->steady_power += from->steady_power;
    to->steady_rest += from->steady_rest;
    add_all(to->rest_power, from->rest_power, BINS);
    add_all(to->error_power, from->error_power, BINS);
    add_all(to->heard_power, from->heard_power, BINS);
}

/// Where the products of inputs `low` <= `high` are.
static int pair_index(int inputs, int low, int high) {
    return low * inputs - low * (low - 1) / 2 + high - low;
}

// MARK: The playback as the speaker plays it

/// A filter of second order.
typedef struct {
    double b0, b1, b2, a1, a2;
} section;

static section low_pass_section(double hz, double q) {
    double w = 2 * PI * hz / RATE;
    double c = cos(w), alpha = sin(w) / (2 * q);
    double a0 = 1 + alpha;
    double b0 = (1 - c) / 2 / a0;
    return (section){b0, (1 - c) / a0, b0, -2 * c / a0, (1 - alpha) / a0};
}

static section high_pass_section(double hz, double q) {
    double w = 2 * PI * hz / RATE;
    double c = cos(w), alpha = sin(w) / (2 * q);
    double a0 = 1 + alpha;
    double b0 = (1 + c) / 2 / a0;
    return (section){b0, -(1 + c) / a0, b0, -2 * c / a0, (1 - alpha) / a0};
}

static void filter(section s, float *x, int count) {
    double z1 = 0, z2 = 0;
    for (int i = 0; i < count; i++) {
        double in = x[i];
        double out = s.b0 * in + z1;
        z1 = s.b1 * in - s.a1 * out + z2;
        z2 = s.b2 * in - s.a2 * out;
        x[i] = (float)out;
    }
}

/// Fourth order, Butterworth.
static void high_pass(double hz, float *x, int count) {
    filter(high_pass_section(hz, 0.5411961), x, count);
    filter(high_pass_section(hz, 1.3065630), x, count);
}

/// Splits a signal at LEVEL_SPLIT and follows the peaks of both halves,
/// LEVEL_AHEAD of time. `count`: more than that.
static void follow_levels(const float *x, int count, float *const half[2], float *const level[2]) {
    memcpy(half[0], x, sizeof(float) * count);
    filter(low_pass_section(LEVEL_SPLIT, sqrt(0.5)), half[0], count);
    for (int i = 0; i < count; i++) half[1][i] = x[i] - half[0][i];
    const double attack = exp(-1 / (LEVEL_ATTACK * RATE));
    const double release = exp(-1 / (LEVEL_RELEASE * RATE));
    for (int k = 0; k < 2; k++) {
        double now = 0;
        for (int i = 0; i < count; i++) {
            double peak = fabs(half[k][i]);
            double kept = peak > now ? attack : release;
            now = kept * now + (1 - kept) * peak;
            level[k][i] = (float)now;
        }
        const int known = count - LEVEL_AHEAD;
        memmove(level[k], level[k] + LEVEL_AHEAD, sizeof(float) * known);
        for (int i = known; i < count; i++) level[k][i] = level[k][known - 1];
    }
}

static double log_level(double level, double mean) {
    double part = level / (mean + 1e-30);
    return log(part > LEVEL_LEAST ? part : LEVEL_LEAST);
}

/// Logarithm of level over mean: every eighth, with straight lines between.
static void log_levels(const float *level, int count, double mean, float *out) {
    float from = (float)log_level(level[0], mean);
    for (int i = 0; i < count; i += 8) {
        int next = i + 8 < count ? i + 8 : count - 1;
        float to = (float)log_level(level[next], mean);
        float step = (to - from) * 0.125f;
        for (int k = 0; k < 8 && i + k < count; k++) out[i + k] = from + k * step;
        from = to;
    }
}

/// Middle (channel 0) or side (channel 1) as a speaker plays it that gives
/// little below `lowest`.
static void take_channel(const float *left, const float *right, int channel, double lowest, int count, float *out) {
    for (int i = 0; i < count; i++) {
        out[i] = channel ? 0.5f * (left[i] - right[i]) : 0.5f * (left[i] + right[i]);
    }
    high_pass(lowest, out, count);
}

/// The features (see FEATURES) of a playback, less their means.
static void find_features(const pb_model *model, const float *middle, int count, float *const feature[FEATURES]) {
    float *half[2] = {floats(count), floats(count)};
    float *level[2] = {floats(count), floats(count)};
    follow_levels(middle, count, half, level);
    for (int k = 0; k < 2; k++) {
        float *u = feature[2 * k];
        float *square = feature[2 * k + 1];
        const float mean = (float)model->log_mean[k];
        const float variance = (float)model->log_variance[k];
        log_levels(level[k], count, model->level_mean[k], u);
        for (int i = 0; i < count; i++) {
            u[i] -= mean;
            square[i] = u[i] * u[i] - variance;
        }
        free(half[k]);
        free(level[k]);
    }
}

/// The speaker's gain follows the level: x += the sum over the features of
/// their gain times (x times the feature), in short frames.
static void follow_level(const pb_plan *plan, const pb_model *model, float *const feature[FEATURES],
                         int count, float *x) {
    const band_map *bands = &plan->short_bands;
    float *gain = floats((size_t)FEATURES * SHORT_BINS);
    for (int j = 0; j < FEATURES; j++) {
        for (int f = 0; f < SHORT_BINS; f++) {
            const double *follow = model->follow[j] + bands->band[f];
            gain[j * SHORT_BINS + f] = (float)(follow[0] * (1 - bands->upper[f]) + follow[1] * bands->upper[f]);
        }
    }
    float *change = floats(count);
    float *frame = floats(SHORT);
    float *scratch = floats(2 * SHORT);
    spectra one = spectra_create(1, SHORT_BINS);
    spectra sum = spectra_create(1, SHORT_BINS);
    for (int from = 0; from + SHORT <= count; from += SHORT / 2) {
        spectra_clear(sum, SHORT_BINS);
        for (int j = 0; j < FEATURES; j++) {
            for (int i = 0; i < SHORT; i++) frame[i] = x[from + i] * feature[j][from + i] * plan->arc[i];
            pb_fft_forward(plan->brief, frame, one.re, one.im, scratch);
            const float *g = gain + j * SHORT_BINS;
            for (int f = 0; f < SHORT_BINS; f++) {
                sum.re[f] += g[f] * one.re[f];
                sum.im[f] += g[f] * one.im[f];
            }
        }
        pb_fft_inverse(plan->brief, sum.re, sum.im, frame, scratch);
        for (int i = 0; i < SHORT; i++) change[from + i] += frame[i] * plan->arc[i];
    }
    for (int i = 0; i < count; i++) x[i] += change[i];
    free(gain);
    free(change);
    free(frame);
    free(scratch);
    spectra_free(one);
    spectra_free(sum);
}

static int follows_level(const pb_model *model) {
    for (int j = 0; j < FEATURES; j++) {
        for (int b = 0; b < PB_BANDS; b++) {
            if (model->follow[j][b] != 0) return 1;
        }
    }
    return 0;
}

/// What the speaker plays.
/// - left, right: `count` samples of the playback from sample `at` of the take.
/// - input: `count` samples for each of the model's inputs.
/// - featured: NULL, or `count` samples for each channel and each feature: the
///   channel times the feature.
static void play(const pb_plan *plan, const pb_model *model, const float *left, const float *right,
                 int count, long long at, long long total, float *const *input, float *const *featured) {
    long long remaining = total - at;
    int end = remaining < 0 ? 0 : remaining > count ? count : (int)remaining;
    for (int c = 0; c < model->channels; c++) {
        take_channel(left, right, c, model->lowest, count, input[c]);
        for (int i = end; i < count; i++) input[c][i] = 0;
    }
    int follows = follows_level(model);
    if (!follows && !featured && !model->level_inputs) return;

    float *feature[FEATURES];
    for (int j = 0; j < FEATURES; j++) feature[j] = floats(count);
    find_features(model, input[0], count, feature);
    if (featured) {
        for (int c = 0; c < model->channels; c++) {
            for (int j = 0; j < FEATURES; j++) {
                float *out = featured[c * FEATURES + j];
                for (int i = 0; i < count; i++) out[i] = input[c][i] * feature[j][i];
            }
        }
    }
    if (follows) {
        for (int c = 0; c < model->channels; c++) follow_level(plan, model, feature, count, input[c]);
    }
    for (int k = 0; k < model->level_inputs; k++) {
        float *out = input[model->channels + k];
        for (int i = 0; i < count; i++) out[i] = input[0][i] * feature[2 * k][i];
    }
    for (int j = 0; j < FEATURES; j++) free(feature[j]);
}

/// Adds to `out` what the microphone gets of the inputs, `count` samples. Each
/// input begins PB_TAPS samples before `out`.
static void add_heard(const pb_plan *plan, const double *path, const float *const *input, int inputs,
                      int count, float *out) {
    float *block = floats(BLOCK);
    float *scratch = floats(2 * BLOCK);
    spectra one = spectra_create(1, BLOCK_BINS);
    spectra sum = spectra_create(1, BLOCK_BINS);
    spectra response = spectra_create(inputs, BLOCK_BINS);
    for (int c = 0; c < inputs; c++) {
        spectra to = nth(response, c, BLOCK_BINS);
        memset(block, 0, sizeof(float) * BLOCK);
        for (int k = 0; k < PB_TAPS; k++) block[k] = (float)path[c * PB_TAPS + k];
        pb_fft_forward(plan->block, block, to.re, to.im, scratch);
    }
    const int hop = BLOCK - PB_TAPS;
    for (int at = 0; at < count; at += hop) {
        int samples = count - at < hop ? count - at : hop;
        spectra_clear(sum, BLOCK_BINS);
        for (int c = 0; c < inputs; c++) {
            block_spectrum(plan->block, input[c] + at, 0, PB_TAPS + samples, block, scratch, one);
            add_product(sum, one, nth(response, c, BLOCK_BINS), BLOCK_BINS);
        }
        pb_fft_inverse(plan->block, sum.re, sum.im, block, scratch);
        for (int k = 0; k < samples; k++) out[at + k] += block[PB_TAPS + k];
    }
    free(block);
    free(scratch);
    spectra_free(one);
    spectra_free(sum);
    spectra_free(response);
}

// MARK: Measuring the playback

static void find_peak(const float *x, int count, double *peak) {
    for (int i = 0; i < count; i++) {
        double size = fabs(x[i]);
        if (size > *peak) *peak = size;
    }
}

/// First round: level x power and power of both halves, power of middle and side.
static void add_levels(const float *middle, const float *side, float *const half[2], float *const level[2],
                       int from, int to, double sums[PB_MEASURED]) {
    for (int i = from; i < to; i++) {
        sums[8] += (double)middle[i] * middle[i];
        sums[9] += (double)side[i] * side[i];
        for (int k = 0; k < 2; k++) {
            double power = (double)half[k][i] * half[k][i];
            sums[2 * k] += level[k][i] * power;
            sums[2 * k + 1] += power;
        }
    }
}

/// Second round: u x power and u^2 x power of both halves.
static void add_log_levels(float *const half[2], float *const u[2], int from, int to, double sums[4]) {
    for (int i = from; i < to; i++) {
        for (int k = 0; k < 2; k++) {
            double power = (double)half[k][i] * half[k][i];
            double now = u[k][i];
            sums[2 * k] += now * power;
            sums[2 * k + 1] += now * now * power;
        }
    }
}

void pb_measure(const float *left, const float *right, int warmup, int count, const double *means,
                double sums[PB_MEASURED]) {
    const int length = warmup + count;
    float *middle = floats(length);
    float *half[2] = {floats(length), floats(length)};
    float *level[2] = {floats(length), floats(length)};
    take_channel(left, right, 0, MEASURED_FROM, length, middle);
    follow_levels(middle, length, half, level);
    if (means) {
        float *u[2] = {floats(length), floats(length)};
        for (int k = 0; k < 2; k++) log_levels(level[k], length, means[k], u[k]);
        add_log_levels(half, u, warmup, length, sums + 4);
        for (int k = 0; k < 2; k++) free(u[k]);
    } else {
        float *side = floats(length);
        take_channel(left, right, 1, MEASURED_FROM, length, side);
        add_levels(middle, side, half, level, warmup, length, sums);
        find_peak(left + warmup, count, &sums[10]);
        find_peak(right + warmup, count, &sums[10]);
        free(side);
    }
    free(middle);
    for (int k = 0; k < 2; k++) {
        free(half[k]);
        free(level[k]);
    }
}

// MARK: Whole frames

/// Room to work on one frame.
typedef struct {
    float *samples;             // PB_FRAME
    float *scratch;
    spectra bins;               // PB_BINS
    float *power, *previous;    // BINS
} workspace;

static workspace workspace_create(void) {
    return (workspace){floats(PB_FRAME), floats(2 * PB_FRAME), spectra_create(1, PB_BINS), floats(BINS), floats(BINS)};
}

static void workspace_free(workspace *work) {
    free(work->samples);
    free(work->scratch);
    spectra_free(work->bins);
    free(work->power);
    free(work->previous);
}

/// The first BINS of the spectrum of the samples in `work`.
static void transform_samples(const pb_plan *plan, workspace *work, spectra to) {
    pb_fft_forward(plan->frame, work->samples, work->bins.re, work->bins.im, work->scratch);
    memcpy(to.re, work->bins.re, sizeof(float) * BINS);
    memcpy(to.im, work->bins.im, sizeof(float) * BINS);
}

static void frame_spectrum(const pb_plan *plan, workspace *work, const float *x, spectra to) {
    for (int k = 0; k < PB_FRAME; k++) work->samples[k] = x[k] * plan->window[k];
    transform_samples(plan, work, to);
}

/// Adds a frame back to a signal, each bin times its weight.
static void add_weighed(const pb_plan *plan, workspace *work, spectra from, const float *weight, float *out) {
    spectra_clear(work->bins, PB_BINS);
    for (int f = 0; f < BINS; f++) {
        work->bins.re[f] = weight[f] * from.re[f];
        work->bins.im[f] = weight[f] * from.im[f];
    }
    pb_fft_inverse(plan->frame, work->bins.re, work->bins.im, work->samples, work->scratch);
    for (int k = 0; k < PB_FRAME; k++) out[k] += work->samples[k] * plan->window[k] * PB_FRAME;
}

static void find_power(spectra from, float *power) {
    for (int f = 0; f < BINS; f++) power[f] = from.re[f] * from.re[f] + from.im[f] * from.im[f];
}

/// Each bin becomes the mean of it and its neighbours. `previous`: gets what
/// was there.
static void smooth(float *power, float *previous) {
    memcpy(previous, power, sizeof(float) * BINS);
    for (int f = 1; f < BINS - 1; f++) power[f] = (previous[f - 1] + previous[f] + previous[f + 1]) * (1.f / 3);
}

/// How much each bin of a frame counts: `use` over what is left there. The bins
/// beside a tone get the weight of its top, so that it has one say, not one in
/// each bin of its skirts.
static void weigh(workspace *work, spectra rest, const float *floor, float use, float *weight) {
    float *power = work->power;
    float *previous = work->previous;
    find_power(rest, power);
    for (int round = 0; round < 2; round++) {
        smooth(power, previous);
        // The last one has one neighbour, which counts twice.
        power[BINS - 1] = (previous[BINS - 1] + 2 * previous[BINS - 2]) * (1.f / 3);
    }
    memcpy(previous, power, sizeof(float) * BINS);
    for (int f = 1; f < BINS - 1; f++) {
        float beside = previous[f - 1] > previous[f + 1] ? previous[f - 1] : previous[f + 1];
        power[f] = beside > previous[f] ? beside : previous[f];
    }
    for (int f = 0; f < LOWEST_BIN; f++) weight[f] = 0;
    for (int f = LOWEST_BIN; f < BINS; f++) weight[f] = use / (power[f] + floor[f]);
}

/// Sums over bins from ..< to of weight x Re(conj(a) b) times 1, u and u^2, u
/// being how far the bin is on its way to the next band.
static void band_moments(const pb_plan *plan, const float *weight, spectra a, spectra b,
                         int from, int to, double out[3]) {
    const float *upper = plan->bands.upper;
    float lane0[MOMENT_LANES] = {0}, lane1[MOMENT_LANES] = {0}, lane2[MOMENT_LANES] = {0};
    int f = from;
    for (; f + MOMENT_LANES <= to; f += MOMENT_LANES) {
        const float *w = weight + f, *u = upper + f;
        const float *ar = a.re + f, *ai = a.im + f;
        const float *br = b.re + f, *bi = b.im + f;
        for (int k = 0; k < MOMENT_LANES; k++) {
            float product = w[k] * (ar[k] * br[k] + ai[k] * bi[k]);
            float first = product * u[k];
            lane0[k] += product;
            lane1[k] += first;
            lane2[k] += first * u[k];
        }
    }
    for (; f < to; f++) {
        float product = weight[f] * (a.re[f] * b.re[f] + a.im[f] * b.im[f]);
        float first = product * upper[f];
        lane0[0] += product;
        lane1[0] += first;
        lane2[0] += first * upper[f];
    }
    out[0] = out[1] = out[2] = 0;
    for (int k = 0; k < MOMENT_LANES; k++) {
        out[0] += lane0[k];
        out[1] += lane1[k];
        out[2] += lane2[k];
    }
}

/// Normal equations for gains per band, for one frame. `matrix` is where the
/// first band of `a` meets that of `b`, in a matrix with rows of `row`.
static void add_band_products(const pb_plan *plan, const float *weight, spectra a, spectra b, double *matrix, int row) {
    for (int band = 0; band < PB_BANDS - 1; band++) {
        double moment[3];
        band_moments(plan, weight, a, b, plan->band_start[band], plan->band_start[band + 1], moment);
        double *lower = matrix + (size_t)band * (row + 1);
        double *upper = lower + row;
        double mixed = moment[1] - moment[2];
        lower[0] += moment[0] - 2 * moment[1] + moment[2];
        lower[1] += mixed;
        upper[0] += mixed;
        upper[1] += moment[2];
    }
}

/// The other side of these equations.
static void add_band_targets(const pb_plan *plan, const float *weight, spectra a, spectra rest, double *target) {
    for (int band = 0; band < PB_BANDS - 1; band++) {
        double moment[3];
        band_moments(plan, weight, a, rest, plan->band_start[band], plan->band_start[band + 1], moment);
        target[band] += moment[0] - moment[1];
        target[band + 1] += moment[1];
    }
}

// MARK: Learning

/// A part of a take that is learned from.
typedef struct {
    const pb_plan *plan;
    const pb_model *model;
    int frames, own_from, own_to;
    int is_even;                                    // see PB_EVENLY
    const double *usable;
    int inputs;
    int length;                                     // samples of the microphone
    int begin, end;                                 // of these, the ones inside the take
    float *input[MOST_INPUTS];                      // the playback from PB_BEFORE before the microphone's
    float *featured[MOST_CHANNELS * FEATURES];      // see `play`. Only for PB_LEVEL
    float *heard;                                   // what the microphone got of it, as far as it's known
    // BINS for each frame.
    spectra played;                                 // the first input
    spectra rest;                                   // the microphone without what it got of the playback
    float *floor;                                   // power that is always taken to be left
    float *weight;
    workspace work;
} part;

static float *bins_of(float *all, int frame) {
    return all + (size_t)frame * BINS;
}

static spectra frame_of(spectra all, int frame) {
    return nth(all, frame, BINS);
}

/// Clears what is before or after the take.
static void keep_inside(const part *p, float *x) {
    for (int i = 0; i < p->begin; i++) x[i] = 0;
    for (int i = p->end; i < p->length; i++) x[i] = 0;
}

/// Nothing is expected where the microphone gave nothing.
static void clear_gaps(const float *mic, int length, float *heard) {
    int run = 0;
    for (int i = 0; i <= length; i++) {
        if (i < length && mic[i] == 0) {
            run++;
            continue;
        }
        if (run >= GAP) memset(heard + i - run, 0, sizeof(float) * run);
        run = 0;
    }
}

static void input_spectrum(part *p, int input, int frame, spectra to) {
    const float *x = p->input[input] + PB_BEFORE + frame * PB_HOP;
    int begin = p->begin - frame * PB_HOP;
    int end = p->end - frame * PB_HOP;
    float *samples = p->work.samples;
    for (int k = 0; k < PB_FRAME; k++) samples[k] = k < begin || k >= end ? 0 : x[k] * p->plan->window[k];
    transform_samples(p->plan, &p->work, to);
}

/// The floor under what is left: what is always there, and a share of the
/// playback for what the model has wrong.
static void set_floor(part *p, int frame) {
    const pb_model *model = p->model;
    const band_map *bands = &p->plan->bands;
    const float always = floor_in_bin(p->plan, model);
    spectra played = frame_of(p->played, frame);
    float *floor = bins_of(p->floor, frame);
    for (int f = 0; f < BINS; f++) {
        const double *share = model->share + bands->band[f];
        const double taken = p->is_even ? 1 : share[0] + bands->upper[f] * (share[1] - share[0]);
        const float expected = (float)(model->scale * taken);
        floor[f] = expected * (played.re[f] * played.re[f] + played.im[f] * played.im[f]) + always;
    }
}

static void weigh_frames(part *p) {
    for (int t = 0; t < p->frames; t++) {
        float use = (float)(p->usable[t] / OVERLAP);
        weigh(&p->work, frame_of(p->rest, t), bins_of(p->floor, t), use, bins_of(p->weight, t));
    }
}

/// Finds out what the microphone got of the playback, as far as it's known, and
/// what is left without it. `start`: sample of the take where the part begins.
static void part_load(part *p, const float *mic, const float *left, const float *right,
                      long long start, long long total, int what) {
    const pb_plan *plan = p->plan;
    const pb_model *model = p->model;
    p->inputs = model_inputs(model);
    p->length = (p->frames - 1) * PB_HOP + PB_FRAME;
    p->begin = (int)clamp((double)-start, 0, p->length);
    p->end = (int)clamp((double)(total - start), 0, p->length);

    int count = PB_BEFORE + p->length + PB_AFTER;
    for (int c = 0; c < p->inputs; c++) p->input[c] = floats(count);
    if (what & PB_LEVEL) {
        for (int k = 0; k < model->channels * FEATURES; k++) p->featured[k] = floats(count);
    }
    play(plan, model, left, right, count, start - PB_BEFORE, total, p->input, what & PB_LEVEL ? p->featured : NULL);

    const float *from[MOST_INPUTS];
    for (int c = 0; c < p->inputs; c++) from[c] = p->input[c] + PB_BEFORE - PB_TAPS;
    p->heard = floats(p->length);
    add_heard(plan, model->path, from, p->inputs, p->length, p->heard);
    keep_inside(p, p->heard);
    clear_gaps(mic, p->length, p->heard);

    float *rest = floats(p->length);
    for (int i = 0; i < p->length; i++) rest[i] = mic[i] - p->heard[i];
    p->work = workspace_create();
    p->rest = spectra_create(p->frames, BINS);
    p->played = spectra_create(p->frames, BINS);
    p->floor = floats((size_t)p->frames * BINS);
    p->weight = floats((size_t)p->frames * BINS);
    for (int t = 0; t < p->frames; t++) {
        frame_spectrum(plan, &p->work, rest + (size_t)t * PB_HOP, frame_of(p->rest, t));
        input_spectrum(p, 0, t, frame_of(p->played, t));
        set_floor(p, t);
    }
    free(rest);
    weigh_frames(p);
}

static void part_free(part *p) {
    for (int c = 0; c < MOST_INPUTS; c++) free(p->input[c]);
    for (int k = 0; k < MOST_CHANNELS * FEATURES; k++) free(p->featured[k]);
    free(p->heard);
    spectra_free(p->played);
    spectra_free(p->rest);
    free(p->floor);
    free(p->weight);
    workspace_free(&p->work);
}

// MARK: Learning the volume

/// What a volume that moves slowly makes likely, added to the normal equations:
/// the next value is `kept` of the last one and something new. `alone` and
/// `together`: inverse of the covariance of the bands, on its diagonal and
/// everywhere.
static void add_volume_prior(double *matrix, int knots, double kept, double alone, double together) {
    const int row = knots * PB_BANDS;
    const double inverse = 1 / (1 - kept * kept);
    for (int k = 0; k < knots; k++) {
        for (int l = k ? k - 1 : 0; l <= k; l++) {
            int at_end = k == 0 || k == knots - 1;
            double factor = l < k ? -kept * inverse : at_end ? inverse : (1 + kept * kept) * inverse;
            for (int a = 0; a < PB_BANDS; a++) {
                double *entry = matrix + (size_t)(k * PB_BANDS + a) * row + l * PB_BANDS;
                for (int b = 0; b < PB_BANDS; b++) entry[b] += factor * (together + (a == b ? alone : 0));
            }
        }
    }
}

/// Solves the normal equations for the volume (`gains`: one for each knot and
/// band) with one of the priors. `evidence`: NULL, or how likely each of the
/// priors makes this part is added to it.
static void solve_volume(int knots, const double *matrix, const double *target, int prior,
                         double *gains, double *evidence) {
    const int size = knots * PB_BANDS;
    const double kept = exp(-(double)PB_HOP / RATE / VOLUME_MEMORY);
    const double inverse = 1 / (1 - kept * kept);
    double *factor = doubles((size_t)size * size);
    double *solved = doubles(size);
    int first = evidence ? 0 : prior;
    int last = evidence ? PRIORS - 1 : prior;
    for (int guess = first; guess <= last; guess++) {
        double shared = pow(10, -5 + guess / 5);
        double single = pow(10, -6 + guess % 5);
        double alone = 1 / single;
        double together = -shared / single / (single + PB_BANDS * shared);
        memcpy(factor, matrix, sizeof(double) * size * size);
        add_volume_prior(factor, knots, kept, alone, together);
        cholesky(size, factor, 1e-12);
        memcpy(solved, target, sizeof(double) * size);
        solve_lower(size, factor, solved);
        if (evidence) {
            double explained = 0, spread = 0;
            for (int j = 0; j < size; j++) explained += solved[j] * solved[j];
            for (int j = 0; j < size; j++) spread += 2 * log(factor[(size_t)j * size + j]);
            double expected = (knots - 1) * PB_BANDS * log(inverse)
                + knots * ((PB_BANDS - 1) * log(alone) - log(single + PB_BANDS * shared));
            evidence[guess] += .5 * (explained - spread + expected);
        }
        if (guess == prior) {
            for (int j = size - 1; j >= 0; j--) {
                double sum = solved[j];
                for (int l = j + 1; l < size; l++) sum -= factor[(size_t)l * size + j] * gains[l];
                gains[j] = sum / factor[(size_t)j * size + j];
            }
        }
    }
    free(factor);
    free(solved);
}

/// The heard playback of each frame in KNOTS_INSIDE pieces, one for each knot
/// that reaches into it: they add up to the frame if all gains are the same.
static spectra cut_at_knots(part *p) {
    spectra pieces = spectra_create((size_t)p->frames * KNOTS_INSIDE, BINS);
    float *samples = p->work.samples;
    for (int t = 0; t < p->frames; t++) {
        const float *x = p->heard + (size_t)t * PB_HOP;
        for (int j = 0; j < KNOTS_INSIDE; j++) {
            int knot = PB_FRAME / 2 + (j - KNOTS_ASIDE) * PB_HOP;
            for (int k = 0; k < PB_FRAME; k++) {
                int away = k > knot ? k - knot : knot - k;
                samples[k] = away < PB_HOP ? x[k] * p->plan->window[k] * (1 - (float)away / PB_HOP) : 0;
            }
            transform_samples(p->plan, &p->work, frame_of(pieces, t * KNOTS_INSIDE + j));
        }
    }
    return pieces;
}

/// Normal equations for the volume at each knot, lower half.
static void add_volume_equations(const part *p, spectra pieces, spectra whole, int size,
                                 double *matrix, double *target) {
    memset(matrix, 0, sizeof(double) * size * size);
    memset(target, 0, sizeof(double) * size);
    for (int t = 0; t < p->frames; t++) {
        const float *weight = bins_of(p->weight, t);
        for (int i = 0; i < KNOTS_INSIDE; i++) {
            spectra piece = frame_of(pieces, t * KNOTS_INSIDE + i);
            int column = (t + i) * PB_BANDS;
            add_band_targets(p->plan, weight, piece, frame_of(whole, t), target + column);
            for (int j = i; j < KNOTS_INSIDE; j++) {
                spectra other = frame_of(pieces, t * KNOTS_INSIDE + j);
                double *entry = matrix + (size_t)(t + j) * PB_BANDS * size + column;
                add_band_products(p->plan, weight, piece, other, entry, size);
            }
        }
    }
    for (int i = 0; i < size * size; i++) matrix[i] /= TIED_BINS;
    for (int i = 0; i < size; i++) target[i] /= TIED_BINS;
}

/// What is left if the volume moves as found.
static void apply_volume(part *p, spectra pieces, spectra whole, const double *gains) {
    const float *upper = p->plan->bands.upper;
    const int *band_start = p->plan->band_start;
    memcpy(p->rest.re, whole.re, sizeof(float) * p->frames * BINS);
    memcpy(p->rest.im, whole.im, sizeof(float) * p->frames * BINS);
    for (int t = 0; t < p->frames; t++) {
        spectra rest = frame_of(p->rest, t);
        for (int j = 0; j < KNOTS_INSIDE; j++) {
            spectra piece = frame_of(pieces, t * KNOTS_INSIDE + j);
            const double *gain = gains + (t + j) * PB_BANDS;
            for (int b = 0; b < PB_BANDS - 1; b++) {
                float from = (float)gain[b];
                float step = (float)(gain[b + 1] - gain[b]);
                for (int f = band_start[b]; f < band_start[b + 1]; f++) {
                    float now = from + step * upper[f];
                    rest.re[f] -= now * piece.re[f];
                    rest.im[f] -= now * piece.im[f];
                }
            }
        }
    }
}

/// Finds the volume over the part and takes it into account from then on.
/// `gains`: PB_BANDS for each owned frame.
static void learn_volume(part *p, pb_sums *sums, float *gains) {
    enum { ROUNDS = 3 };
    // The first knot is KNOTS_ASIDE before the first frame's middle.
    const int knots = p->frames - 1 + KNOTS_INSIDE;
    const int size = knots * PB_BANDS;
    double *matrix = doubles((size_t)size * size);
    double *target = doubles(size);
    double *found = doubles(size);
    spectra pieces = cut_at_knots(p);
    spectra whole = p->rest;
    p->rest = spectra_create(p->frames, BINS);
    for (int round = 1; round <= ROUNDS; round++) {
        add_volume_equations(p, pieces, whole, size, matrix, target);
        solve_volume(knots, matrix, target, p->model->volume_prior, found, round == ROUNDS ? sums->evidence : NULL);
        apply_volume(p, pieces, whole, found);
        weigh_frames(p);
    }
    for (int t = p->own_from; t < p->own_to; t++) sums->volume_frames += p->usable[t];
    const double *own = found + (p->own_from + KNOTS_ASIDE) * PB_BANDS;
    for (int k = 0; k < (p->own_to - p->own_from) * PB_BANDS; k++) gains[k] = (float)own[k];
    free(matrix);
    free(target);
    free(found);
    spectra_free(pieces);
    spectra_free(whole);
}

// MARK: Learning whether it is one held chord

/// How much a frame of the heard playback is like one that comes later.
static void compare_frames(spectra now, spectra later, pb_sums *sums) {
    for (int f = BIN_300; f < BIN_8000; f++) {
        double *steady = sums->steady[f];
        steady[0] += later.re[f] * now.re[f] + later.im[f] * now.im[f];
        steady[1] += later.im[f] * now.re[f] - later.re[f] * now.im[f];
        steady[2] += now.re[f] * now.re[f] + now.im[f] * now.im[f];
        steady[3] += later.re[f] * later.re[f] + later.im[f] * later.im[f];
    }
}

/// How much of the playback is in bins where more than a quarter is left.
static void find_unexplained(spectra heard, spectra rest, pb_sums *sums) {
    for (int f = BIN_300; f < BIN_8000; f++) {
        double heard_power = 0, rest_power = 0;
        for (int k = f - 1; k <= f + 1; k++) {
            heard_power += heard.re[k] * heard.re[k] + heard.im[k] * heard.im[k];
            rest_power += rest.re[k] * rest.re[k] + rest.im[k] * rest.im[k];
        }
        double power = heard.re[f] * heard.re[f] + heard.im[f] * heard.im[f];
        sums->steady_power += power;
        if (rest_power > .25 * heard_power) sums->steady_rest += power;
    }
}

static void learn_steady(part *p, pb_sums *sums) {
    spectra heard = spectra_create(p->frames, BINS);
    for (int t = p->own_from; t < p->frames; t++) {
        frame_spectrum(p->plan, &p->work, p->heard + (size_t)t * PB_HOP, frame_of(heard, t));
    }
    for (int t = p->own_from; t < p->own_to; t++) {
        if (t + FRAMES_APART < p->frames) compare_frames(frame_of(heard, t), frame_of(heard, t + FRAMES_APART), sums);
        find_unexplained(frame_of(heard, t), frame_of(p->rest, t), sums);
    }
    spectra_free(heard);
}

// MARK: Learning how the speaker follows the level

static void learn_level(part *p, pb_sums *sums) {
    const int channels = p->model->channels;
    const int own = p->own_to - p->own_from;
    // What the microphone gets of the playback times each feature.
    spectra heard = spectra_create((size_t)FEATURES * own, BINS);
    float *x = floats(p->length);
    for (int j = 0; j < FEATURES; j++) {
        const float *from[MOST_CHANNELS];
        for (int c = 0; c < channels; c++) from[c] = p->featured[c * FEATURES + j] + PB_BEFORE - PB_TAPS;
        memset(x, 0, sizeof(float) * p->length);
        add_heard(p->plan, p->model->path, from, channels, p->length, x);
        keep_inside(p, x);
        for (int t = 0; t < own; t++) {
            frame_spectrum(p->plan, &p->work, x + (size_t)(p->own_from + t) * PB_HOP, frame_of(heard, j * own + t));
        }
    }
    for (int t = 0; t < own; t++) {
        const float *weight = bins_of(p->weight, p->own_from + t);
        spectra rest = frame_of(p->rest, p->own_from + t);
        for (int i = 0; i < FEATURES; i++) {
            spectra one = frame_of(heard, i * own + t);
            add_band_targets(p->plan, weight, one, rest, sums->follow_target + i * PB_BANDS);
            for (int j = i; j < FEATURES; j++) {
                double *entry = sums->follow_matrix + (j * FOLLOWS + i) * PB_BANDS;
                add_band_products(p->plan, weight, one, frame_of(heard, j * own + t), entry, FOLLOWS);
            }
        }
    }
    free(x);
    spectra_free(heard);
}

// MARK: Learning the path

/// What is left, weighed, as a signal again, is correlated with each input: how
/// much every tap would still explain.
static void add_pull(part *p, pb_sums *sums) {
    const pb_plan *plan = p->plan;
    float *signal = floats(p->length);
    for (int t = p->own_from; t < p->own_to; t++) {
        add_weighed(plan, &p->work, frame_of(p->rest, t), bins_of(p->weight, t), signal + (size_t)t * PB_HOP);
    }
    float *block = floats(BLOCK);
    float *scratch = floats(2 * BLOCK);
    spectra late = spectra_create(1, BLOCK_BINS);
    spectra early = spectra_create(1, BLOCK_BINS);
    spectra sum = spectra_create(p->inputs, BLOCK_BINS);
    const int hop = BLOCK - PB_TAPS;
    const int end = (p->own_to - 1) * PB_HOP + PB_FRAME;
    for (int at = p->own_from * PB_HOP; at < end; at += hop) {
        int samples = p->length - at < hop ? p->length - at : hop;
        block_spectrum(plan->block, signal + at, PB_TAPS, samples, block, scratch, late);
        for (int c = 0; c < p->inputs; c++) {
            const float *from = p->input[c] + PB_BEFORE - PB_TAPS + at;
            block_spectrum(plan->block, from, 0, PB_TAPS + samples, block, scratch, early);
            add_correlation(nth(sum, c, BLOCK_BINS), early, late, BLOCK_BINS);
        }
    }
    for (int c = 0; c < p->inputs; c++) {
        spectra one = nth(sum, c, BLOCK_BINS);
        double *pull = sums->pull + c * PB_TAPS;
        pb_fft_inverse(plan->block, one.re, one.im, block, scratch);
        for (int k = 0; k < PB_TAPS; k++) pull[k] += block[k];
    }
    free(signal);
    free(block);
    free(scratch);
    spectra_free(late);
    spectra_free(early);
    spectra_free(sum);
}

/// Products of each pair of inputs in one frame.
static void add_products(const spectra input[MOST_INPUTS], int inputs, const float *weight, pb_sums *sums) {
    for (int c = 0; c < inputs; c++) {
        for (int d = c; d < inputs; d++) {
            const float *restrict ar = input[c].re, *restrict ai = input[c].im;
            const float *restrict br = input[d].re, *restrict bi = input[d].im;
            double (*restrict products)[2] = sums->products[pair_index(inputs, c, d)];
            for (int f = LOWEST_BIN; f < BINS; f++) {
                products[f][0] += weight[f] * (ar[f] * br[f] + ai[f] * bi[f]);
                products[f][1] += weight[f] * (ar[f] * bi[f] - ai[f] * br[f]);
            }
        }
    }
}

/// How much is left where the playback sounds, as a part of what the microphone
/// gets of it. The logarithm is what is averaged: a loud note of the person
/// hides the playback, and shouldn't say that much of it was left.
static void add_rest(part *p, int frame, pb_sums *sums) {
    const band_map *bands = &p->plan->bands;
    const float per_path = (float)(1 / (p->model->scale + 1e-30));
    const float quiet = floor_in_bin(p->plan, p->model) * per_path;
    spectra rest = frame_of(p->rest, frame);
    spectra played = frame_of(p->played, frame);
    float *power = p->work.power;
    find_power(rest, power);
    for (int f = LOWEST_BIN; f < BINS - 1; f++) {
        float full = played.re[f] * played.re[f] + played.im[f] * played.im[f];
        // Where the playback is that quiet, other noise would pass for it.
        if (full < 8 * quiet) continue;
        float share = logf(((power[f - 1] + power[f] + power[f + 1]) * per_path / 3 + 1e-6f * full) / full);
        int b = bands->band[f];
        float upper = bands->upper[f];
        sums->rest_log[b] += (1 - upper) * full * share;
        sums->rest_log[b + 1] += upper * full * share;
        sums->rest_weight[b] += (1 - upper) * full;
        sums->rest_weight[b + 1] += upper * full;
    }
}

static void learn_path(part *p, pb_sums *sums) {
    add_pull(p, sums);
    spectra others = spectra_create(p->inputs, BINS);
    spectra input[MOST_INPUTS];
    for (int c = 1; c < p->inputs; c++) input[c] = frame_of(others, c);
    for (int t = p->own_from; t < p->own_to; t++) {
        input[0] = frame_of(p->played, t);
        for (int c = 1; c < p->inputs; c++) input_spectrum(p, c, t, input[c]);
        add_products(input, p->inputs, bins_of(p->weight, t), sums);
        if (p->usable[t] > 0) add_rest(p, t, sums);
        sums->frames += p->usable[t];
    }
    spectra_free(others);
}

// MARK: Learning what is at stake

static void add_power(spectra from, double *to) {
    for (int f = LOWEST_BIN; f < BINS; f++) to[f] += from.re[f] * from.re[f] + from.im[f] * from.im[f];
}

static void learn_stake(part *p, pb_sums *sums) {
    const float *from[MOST_INPUTS];
    for (int c = 0; c < p->inputs; c++) from[c] = p->input[c] + PB_BEFORE - PB_TAPS;
    float *error = floats(p->length);
    add_heard(p->plan, p->model->draw, from, p->inputs, p->length, error);
    keep_inside(p, error);
    spectra one = spectra_create(1, BINS);
    for (int t = p->own_from; t < p->own_to; t++) {
        add_power(frame_of(p->rest, t), sums->rest_power);
        frame_spectrum(p->plan, &p->work, error + (size_t)t * PB_HOP, one);
        add_power(one, sums->error_power);
        frame_spectrum(p->plan, &p->work, p->heard + (size_t)t * PB_HOP, one);
        add_power(one, sums->heard_power);
    }
    free(error);
    spectra_free(one);
}

void pb_learn(const pb_plan *plan, const pb_model *model, const float *mic, const float *left, const float *right,
              long long at, long long total, int frames, int own_from, int own_to, const double *usable,
              const double *audible, int what, pb_sums *sums, float *gains) {
    part p = {.plan = plan, .model = model, .frames = frames, .own_from = own_from, .own_to = own_to,
              .is_even = (what & PB_EVENLY) != 0, .usable = usable};
    part_load(&p, mic, left, right, at - PB_FRAME / 2, total, what);
    if (what & PB_GAINS) learn_volume(&p, sums, gains + (at / PB_HOP + own_from) * PB_BANDS);
    // The volume is learned from every frame, the rest only from these.
    p.usable = audible;
    for (int t = 0; t < frames; t++) {
        if (audible[t] <= 0) memset(bins_of(p.weight, t), 0, sizeof(float) * BINS);
    }
    if (what & PB_STEADY) learn_steady(&p, sums);
    if (what & PB_LEVEL) learn_level(&p, sums);
    if (what & PB_PATH) learn_path(&p, sums);
    if (what & PB_STAKE) learn_stake(&p, sums);
    part_free(&p);
}

// MARK: The most likely path

// The path is unknown, but every tap has a power that is expected of it. With T
// for how the taps depend on each other through the playback, and S for the
// square roots of these powers on a diagonal, the most likely path is S u, where
//     (1 + S T S) u = S (what the taps would explain).
// That is solved by conjugate gradients. T is only ever used as a filter. To get
// there in few steps, an approximate inverse is applied in each: exact for the
// taps around the arrival, where nearly all of the sound is, and, for pieces of
// the path in which the expected power changes little, one that treats a piece
// as if it went on forever.

enum {
    /// The taps that are solved exactly, for one or two inputs. With more it is
    /// half as many of each.
    EXACT_FROM = 180,
    EXACT_TAPS = 480,
    PIECES = 4,
    PIECE_2 = 1200,
    PIECE_3 = 3000,
};

typedef struct {
    const pb_plan *plan;
    int inputs, taps;               // taps of all inputs together
    float *root;                    // S: for each tap
    spectra correlation;            // T: PATH_BINS for each pair of inputs
    spectra tapered;                // the same with distant taps less dependent
    // The approximate inverse.
    int exact;                      // taps of each input that are solved exactly
    double *factor, *solved;
    float *fade[PIECES];            // PB_TAPS each
    spectra inverse[PIECES];        // PATH_BINS for each input with each
    // Conjugate gradients, one value for each tap.
    float *residual, *improved, *direction, *image, *scaled;
    // Room for transforms.
    spectra in, out;                // PATH_BINS for each input
    float *samples, *scratch;
} solver;

/// The spectrum for inputs a and b, in either order.
static void copy_pair(const solver *s, spectra from, int a, int b, spectra to) {
    int low = a < b ? a : b;
    int high = a < b ? b : a;
    float sign = a <= b ? 1 : -1;
    spectra pair = nth(from, pair_index(s->inputs, low, high), PATH_BINS);
    for (int f = 0; f < PATH_BINS; f++) {
        to.re[f] = pair.re[f];
        to.im[f] = sign * pair.im[f];
    }
}

/// Reads T from the sums. Only differences of less than PB_TAPS between two taps
/// matter, so spectra of whole frames shrink to PATH_BINS.
static void load_correlations(solver *s, const pb_sums *sums) {
    const int pairs = s->inputs * (s->inputs + 1) / 2;
    s->correlation = spectra_create(pairs, PATH_BINS);
    s->tapered = spectra_create(pairs, PATH_BINS);
    spectra whole = spectra_create(1, PB_BINS);
    float *lags = floats(PATH_BLOCK);
    for (int pair = 0; pair < pairs; pair++) {
        for (int f = 0; f < PB_BINS; f++) {
            whole.re[f] = (float)sums->products[pair][f][0];
            whole.im[f] = (float)sums->products[pair][f][1];
        }
        pb_fft_inverse(s->plan->frame, whole.re, whole.im, s->samples, s->scratch);
        for (int j = 0; j < PB_TAPS; j++) lags[j] = s->samples[j] * PB_FRAME;
        lags[PB_TAPS] = 0;
        for (int j = 1; j < PB_TAPS; j++) lags[PATH_BLOCK - j] = s->samples[PB_FRAME - j] * PB_FRAME;
        spectra exact = nth(s->correlation, pair, PATH_BINS);
        pb_fft_forward(s->plan->path, lags, exact.re, exact.im, s->scratch);
        // The taper keeps the spectra positive, which an inverse needs.
        for (int j = 1; j < PB_TAPS; j++) {
            float taper = 1 - (float)j / PB_TAPS;
            lags[j] *= taper;
            lags[PATH_BLOCK - j] *= taper;
        }
        spectra tapered = nth(s->tapered, pair, PATH_BINS);
        pb_fft_forward(s->plan->path, lags, tapered.re, tapered.im, s->scratch);
    }
    spectra_free(whole);
    free(lags);
}

/// The tap at `index` of those that are solved exactly.
static int exact_tap(const solver *s, int index) {
    return index / s->exact * PB_TAPS + EXACT_FROM + index % s->exact;
}

/// Fills `factor` with what the exact block has to invert.
/// `more`: how much of itself is added to the diagonal.
static void fill_exact(solver *s, double more) {
    const int exact = s->exact;
    const int size = s->inputs * exact;
    spectra pair = spectra_create(1, PATH_BINS);
    for (int a = 0; a < s->inputs; a++) {
        for (int b = 0; b <= a; b++) {
            copy_pair(s, s->correlation, a, b, pair);
            pb_fft_inverse(s->plan->path, pair.re, pair.im, s->samples, s->scratch);
            for (int x = 0; x < exact; x++) {
                double *row = s->factor + (size_t)(a * exact + x) * size + b * exact;
                for (int y = 0; y < exact; y++) row[y] = s->samples[(x - y + PATH_BLOCK) & (PATH_BLOCK - 1)];
            }
        }
    }
    spectra_free(pair);
    for (int a = 0; a < size; a++) {
        double *row = s->factor + (size_t)a * size;
        double root = s->root[exact_tap(s, a)];
        for (int b = 0; b <= a; b++) row[b] *= root * s->root[exact_tap(s, b)];
        row[a] = row[a] * (1 + more) + 1;
    }
}

static void build_exact(solver *s) {
    const int size = s->inputs * s->exact;
    s->factor = doubles((size_t)size * size);
    s->solved = doubles(size);
    // A little more on the diagonal, for what rounding does to a pure tone. If
    // a tone is loud in the playback and all but absent from the microphone, as
    // when the volume went down in the middle of it, that takes more.
    for (double more = 1e-7; more < 1; more *= 10) {
        fill_exact(s, more);
        if (cholesky(size, s->factor, 1e-2) == 0) break;
    }
}

/// From 0 to 1 around `middle`.
static double fade_in(int tap, int middle, int width) {
    return clamp((tap - (middle - width / 2.0)) / width, 0, 1);
}

/// Where each piece fades in and out. `typical`: root of the expected power in
/// it, for each input.
static void build_fade(solver *s, int piece, double typical[MOST_INPUTS]) {
    const int edges[PIECES + 1] = {
        EXACT_FROM + s->exact / 2, PIECE_2, PIECE_3, PIECE_3 + (PB_TAPS - PIECE_3) / 2, PB_TAPS
    };
    const int start = edges[piece], end = edges[piece + 1];
    const int in = piece ? (start - edges[piece - 1]) / 4 : s->exact / 2;
    const int out = (end - start) / 4;
    const int is_last = piece == PIECES - 1;
    double total = 0, log_root[MOST_INPUTS] = {0};
    float *fade = s->fade[piece] = floats(PB_TAPS);
    for (int k = 0; k < PB_TAPS; k++) {
        double share = fade_in(k, start, in) * (is_last ? 1 : 1 - fade_in(k, end, out));
        fade[k] = (float)sqrt(share);
        total += share;
        for (int c = 0; c < s->inputs; c++) log_root[c] += share * log(s->root[c * PB_TAPS + k] + 1e-30);
    }
    for (int c = 0; c < s->inputs; c++) typical[c] = exp(log_root[c] / total);
}

/// A complex matrix with room for its inverse beside it.
typedef struct {
    double re[MOST_INPUTS][2 * MOST_INPUTS], im[MOST_INPUTS][2 * MOST_INPUTS];
} wide_matrix;

/// Turns [matrix, 1] into [1, inverse].
static void invert_wide(int n, wide_matrix *m) {
    for (int k = 0; k < n; k++) {
        double pivot_r = m->re[k][k], pivot_i = m->im[k][k];
        double power = pivot_r * pivot_r + pivot_i * pivot_i;
        for (int j = 0; j < 2 * n; j++) {
            double x = m->re[k][j], y = m->im[k][j];
            m->re[k][j] = (x * pivot_r + y * pivot_i) / power;
            m->im[k][j] = (y * pivot_r - x * pivot_i) / power;
        }
        for (int l = 0; l < n; l++) {
            if (l == k) continue;
            double x = m->re[l][k], y = m->im[l][k];
            for (int j = 0; j < 2 * n; j++) {
                m->re[l][j] -= x * m->re[k][j] - y * m->im[k][j];
                m->im[l][j] -= x * m->im[k][j] + y * m->re[k][j];
            }
        }
    }
}

static void build_pieces(solver *s) {
    const int inputs = s->inputs;
    const int entries = inputs * inputs;
    spectra dependence = spectra_create(entries, PATH_BINS);
    for (int entry = 0; entry < entries; entry++) {
        copy_pair(s, s->tapered, entry / inputs, entry % inputs, nth(dependence, entry, PATH_BINS));
    }
    for (int piece = 0; piece < PIECES; piece++) {
        double root[MOST_INPUTS];
        build_fade(s, piece, root);
        spectra inverse = s->inverse[piece] = spectra_create(entries, PATH_BINS);
        for (int f = 0; f < PATH_BINS; f++) {
            wide_matrix m = {0};
            for (int a = 0; a < inputs; a++) {
                for (int b = 0; b < inputs; b++) {
                    size_t at = (size_t)(a * inputs + b) * PATH_BINS + f;
                    m.re[a][b] = dependence.re[at] * root[a] * root[b] * (a == b ? 1 + 1e-6 : 1) + (a == b);
                    m.im[a][b] = a == b ? 0 : dependence.im[at] * root[a] * root[b];
                }
                m.re[a][inputs + a] = 1;
            }
            invert_wide(inputs, &m);
            for (int a = 0; a < inputs; a++) {
                for (int b = 0; b < inputs; b++) {
                    size_t at = (size_t)(a * inputs + b) * PATH_BINS + f;
                    inverse.re[at] = (float)m.re[a][inputs + b];
                    inverse.im[at] = (float)m.im[a][inputs + b];
                }
            }
        }
    }
    spectra_free(dependence);
}

static void solver_open(solver *s, const pb_plan *plan, const pb_sums *sums, const double *expected) {
    memset(s, 0, sizeof *s);
    s->plan = plan;
    s->inputs = sums->inputs;
    s->taps = s->inputs * PB_TAPS;
    s->exact = s->inputs > 2 ? EXACT_TAPS / 2 : EXACT_TAPS;
    s->in = spectra_create(s->inputs, PATH_BINS);
    s->out = spectra_create(s->inputs, PATH_BINS);
    s->samples = floats(PB_FRAME);
    s->scratch = floats(2 * PB_FRAME);
    s->residual = floats(s->taps);
    s->improved = floats(s->taps);
    s->direction = floats(s->taps);
    s->image = floats(s->taps);
    s->scaled = floats(s->taps);
    s->root = floats(s->taps);
    for (int k = 0; k < s->taps; k++) s->root[k] = (float)sqrt(expected[k]);
    load_correlations(s, sums);
    build_exact(s);
    build_pieces(s);
}

static void solver_close(solver *s) {
    spectra_free(s->in);
    spectra_free(s->out);
    free(s->samples);
    free(s->scratch);
    free(s->residual);
    free(s->improved);
    free(s->direction);
    free(s->image);
    free(s->scaled);
    free(s->root);
    spectra_free(s->correlation);
    spectra_free(s->tapered);
    free(s->factor);
    free(s->solved);
    for (int piece = 0; piece < PIECES; piece++) {
        free(s->fade[piece]);
        spectra_free(s->inverse[piece]);
    }
}

/// to = T path
static void apply_correlations(solver *s, const float *path, float *to) {
    const pb_fft *fft = s->plan->path;
    for (int c = 0; c < s->inputs; c++) {
        block_spectrum(fft, path + (size_t)c * PB_TAPS, 0, PB_TAPS, s->samples, s->scratch, nth(s->in, c, PATH_BINS));
        spectra_clear(nth(s->out, c, PATH_BINS), PATH_BINS);
    }
    for (int c = 0; c < s->inputs; c++) {
        for (int d = c; d < s->inputs; d++) {
            spectra pair = nth(s->correlation, pair_index(s->inputs, c, d), PATH_BINS);
            add_product(nth(s->out, c, PATH_BINS), pair, nth(s->in, d, PATH_BINS), PATH_BINS);
            if (d > c) add_correlation(nth(s->out, d, PATH_BINS), pair, nth(s->in, c, PATH_BINS), PATH_BINS);
        }
    }
    for (int c = 0; c < s->inputs; c++) {
        spectra one = nth(s->out, c, PATH_BINS);
        pb_fft_inverse(fft, one.re, one.im, s->samples, s->scratch);
        memcpy(to + (size_t)c * PB_TAPS, s->samples, sizeof(float) * PB_TAPS);
    }
}

/// The approximate inverse for one piece of the path, added.
static void improve_piece(solver *s, int piece, const float *from, float *to) {
    const pb_fft *fft = s->plan->path;
    const float *fade = s->fade[piece];
    float *samples = s->samples;
    for (int c = 0; c < s->inputs; c++) {
        const float *x = from + (size_t)c * PB_TAPS;
        spectra in = nth(s->in, c, PATH_BINS);
        for (int k = 0; k < PB_TAPS; k++) samples[k] = x[k] * fade[k];
        memset(samples + PB_TAPS, 0, sizeof(float) * (PATH_BLOCK - PB_TAPS));
        pb_fft_forward(fft, samples, in.re, in.im, s->scratch);
    }
    spectra sum = s->out;
    for (int c = 0; c < s->inputs; c++) {
        float *y = to + (size_t)c * PB_TAPS;
        spectra_clear(sum, PATH_BINS);
        for (int d = 0; d < s->inputs; d++) {
            spectra inverse = nth(s->inverse[piece], c * s->inputs + d, PATH_BINS);
            add_product(sum, inverse, nth(s->in, d, PATH_BINS), PATH_BINS);
        }
        pb_fft_inverse(fft, sum.re, sum.im, samples, s->scratch);
        for (int k = 0; k < PB_TAPS; k++) y[k] += samples[k] * fade[k];
    }
}

/// to = about (1 + S T S)^-1 from
static void improve(solver *s, const float *from, float *to) {
    const int size = s->inputs * s->exact;
    for (int a = 0; a < size; a++) s->solved[a] = from[exact_tap(s, a)];
    solve_lower(size, s->factor, s->solved);
    solve_upper(size, s->factor, s->solved);
    memset(to, 0, sizeof(float) * s->taps);
    for (int a = 0; a < size; a++) to[exact_tap(s, a)] = (float)s->solved[a];
    for (int piece = 0; piece < PIECES; piece++) improve_piece(s, piece, from, to);
}

/// Solves (1 + S T S) u = residual, until what is left of that is `enough`.
static void conjugate_gradients(solver *s, double enough, float *u) {
    const int taps = s->taps;
    const float *root = s->root;
    float *residual = s->residual, *improved = s->improved, *direction = s->direction;
    float *image = s->image, *scaled = s->scaled;
    memset(u, 0, sizeof(float) * taps);
    improve(s, residual, improved);
    memcpy(direction, improved, sizeof(float) * taps);
    double size = dot_floats(residual, improved, taps);
    for (int step = 0; step < MOST_STEPS && size > enough; step++) {
        for (int k = 0; k < taps; k++) scaled[k] = root[k] * direction[k];
        apply_correlations(s, scaled, image);
        for (int k = 0; k < taps; k++) image[k] = direction[k] + root[k] * image[k];
        double along = dot_floats(direction, image, taps);
        // Only rounding is left.
        if (!(along > 0)) break;
        float ahead = (float)(size / along);
        for (int k = 0; k < taps; k++) {
            u[k] += ahead * direction[k];
            residual[k] -= ahead * image[k];
        }
        improve(s, residual, improved);
        double next = dot_floats(residual, improved, taps);
        float kept = (float)(next / size);
        for (int k = 0; k < taps; k++) direction[k] = improved[k] + kept * direction[k];
        size = next;
    }
}

/// The path that the sums and the expected powers make most likely. `path`: the
/// one that was known when the sums were made.
static void find_path(solver *s, const double *all_pull, double *path) {
    const int taps = s->taps;
    const float *root = s->root;
    float *pull = floats(taps);
    float *u = floats(taps);
    for (int k = 0; k < taps; k++) pull[k] = (float)all_pull[k];
    // How large the right side would be for a path from nothing.
    for (int k = 0; k < taps; k++) s->scaled[k] = (float)path[k];
    apply_correlations(s, s->scaled, s->image);
    for (int k = 0; k < taps; k++) s->direction[k] = root[k] * (pull[k] + s->image[k]);
    improve(s, s->direction, s->improved);
    double full = dot_floats(s->direction, s->improved, taps);
    // Only the change from the known path is solved for.
    for (int k = 0; k < taps; k++) {
        s->residual[k] = root[k] * pull[k] - (float)(path[k] / (root[k] > 1e-15f ? root[k] : 1e-15f));
    }
    conjugate_gradients(s, PATH_PRECISION * PATH_PRECISION * full, u);
    for (int k = 0; k < taps; k++) path[k] += root[k] * u[k];
    free(pull);
    free(u);
}

/// A normally distributed number (xorshift and Box-Muller), the same ones on
/// every machine.
static double gauss(unsigned long long *state) {
    double uniform[2];
    for (int k = 0; k < 2; k++) {
        *state ^= *state << 13;
        *state ^= *state >> 7;
        *state ^= *state << 17;
        uniform[k] = ((*state >> 11) + 0.5) / 9007199254740992.0;
    }
    return sqrt(-2 * log(uniform[0])) * cos(2 * PI * uniform[1]);
}

/// Factor of the inputs' products in bin f: a lower triangle, for which
/// `m` times its conjugate transpose is what the sums say.
static void factor_products(const pb_sums *sums, int f, wide_matrix *m) {
    const int inputs = sums->inputs;
    for (int c = 0; c < inputs; c++) {
        for (int d = 0; d <= c; d++) {
            const double *product = sums->products[pair_index(inputs, d, c)][f];
            double re = product[0], im = -product[1];
            for (int e = 0; e < d; e++) {
                re -= m->re[c][e] * m->re[d][e] + m->im[c][e] * m->im[d][e];
                im -= m->im[c][e] * m->re[d][e] - m->re[c][e] * m->im[d][e];
            }
            if (c == d) {
                m->re[c][c] = re > product[0] * 1e-9 && re > 0 ? sqrt(re) : 0;
                m->im[c][c] = 0;
            } else {
                double pivot = m->re[d][d];
                m->re[c][d] = pivot > 0 ? re / pivot : 0;
                m->im[c][d] = pivot > 0 ? im / pivot : 0;
            }
        }
    }
}

/// Noise as the pull of each tap would have if nothing but noise were left.
static void draw_pull(solver *s, const pb_sums *sums, unsigned long long *state, float *pull) {
    const int inputs = s->inputs;
    spectra noise = spectra_create(inputs, PB_BINS);
    for (int f = 0; f < PB_BINS; f++) {
        wide_matrix m;
        double x[MOST_INPUTS], y[MOST_INPUTS];
        const double size = f == 0 || f == PB_BINS - 1 ? 0 : sqrt(.5);
        factor_products(sums, f, &m);
        for (int c = 0; c < inputs; c++) {
            x[c] = gauss(state) * size;
            y[c] = gauss(state) * size;
        }
        for (int c = 0; c < inputs; c++) {
            double re = 0, im = 0;
            for (int e = 0; e <= c; e++) {
                re += m.re[c][e] * x[e] - m.im[c][e] * y[e];
                im += m.re[c][e] * y[e] + m.im[c][e] * x[e];
            }
            spectra to = nth(noise, c, PB_BINS);
            to.re[f] = (float)re;
            to.im[f] = (float)im;
        }
    }
    for (int c = 0; c < inputs; c++) {
        spectra from = nth(noise, c, PB_BINS);
        pb_fft_inverse(s->plan->frame, from.re, from.im, s->samples, s->scratch);
        for (int k = 0; k < PB_TAPS; k++) pull[c * PB_TAPS + k] = s->samples[k] * PB_FRAME;
    }
    spectra_free(noise);
}

/// How far from the truth the path may be: one example, drawn at random from
/// all that the take leaves possible.
static void draw_error(solver *s, const pb_sums *sums, int seed, double *draw) {
    const int taps = s->taps;
    unsigned long long state = 88172645463325252ull + (unsigned long long)seed * 7919;
    float *pull = floats(taps);
    float *u = floats(taps);
    draw_pull(s, sums, &state, pull);
    for (int k = 0; k < taps; k++) s->residual[k] = s->root[k] * pull[k] + (float)gauss(&state);
    improve(s, s->residual, s->improved);
    double full = dot_floats(s->residual, s->improved, taps);
    conjugate_gradients(s, DRAW_PRECISION * full * DRAW_PRECISION, u);
    for (int k = 0; k < taps; k++) draw[k] = s->root[k] * u[k];
    free(pull);
    free(u);
}

// MARK: What is expected of a path

static double decibels(double power) {
    return 10 * log10(power > 1e-30 ? power : 1e-30);
}

/// The shape of a path before anything is known, of power 1: direct sound that
/// dies down within a millisecond, and the room. `rise`: samples in which it
/// gets there.
static void set_shape(int arrival, double rise, int channels, int level_inputs, double *shape) {
    double *direct = doubles(PB_TAPS);
    double *room = doubles(PB_TAPS);
    double direct_sum = 0, room_sum = 0;
    for (int k = 0; k < PB_TAPS; k++) {
        double late = k - arrival;
        direct[k] = late >= 0 ? exp(-late / CASE_FADE) : exp(late / rise);
        room[k] = late >= ROOM_START ? exp(-13.8 * late / RATE / ROOM_FADE) : 0;
        direct_sum += direct[k];
        room_sum += room[k];
    }
    for (int k = 0; k < PB_TAPS; k++) {
        double power = direct[k] / direct_sum + room[k] / room_sum * pow(10, ROOM_LEVEL / 10.) + 1e-9;
        shape[k] = power;
        if (channels > 1) shape[PB_TAPS + k] = SIDE_POWER * power;
        for (int c = channels; c < channels + level_inputs; c++) shape[c * PB_TAPS + k] = LEVEL_POWER * power;
    }
    free(direct);
    free(room);
}

void pb_model_begin(pb_model *model, const pb_sums *sums, double ratio) {
    // Without a path, the weights are one over the microphone's power. The mean
    // of that over the take favours quiet moments, for which 3 dB make up.
    double mean = 0;
    for (int f = BIN_600; f < BIN_6000; f++) {
        mean += decibels(sums->frames / fmax(sums->products[0][f][0] * OVERLAP, 1e-30));
    }
    mean = mean / (BIN_6000 - BIN_600) + 3;
    double most = decibels(ratio);
    model->scale = pow(10, (mean < most ? mean : most) / 10);
    set_shape(model->arrival, RISE_AT_FIRST, model->channels, 0, model->expected);
    for (int k = 0; k < model->channels * PB_TAPS; k++) model->expected[k] *= model->scale;
}

/// Groups of taps whose level is learned, from the arrival on. The first two are
/// before the sound, where nothing is learned.
enum { GROUPS = 11, FIRST_GROUP = 2 };
static const int group_edges[GROUPS + 1] = {-240, -64, -12, 12, 48, 96, 192, 384, 960, 1920, 3840, PB_TAPS};

/// Finds the tap with the direct sound: the loudest one near PB_LEAD.
static void find_arrival(pb_model *model) {
    double most = -1;
    for (int k = PB_LEAD / 2; k < PB_LEAD * 3 / 2; k++) {
        double power = 0;
        for (int j = k - 1; j <= k + 1; j++) power += model->path[j] * model->path[j];
        if (power > most) {
            most = power;
            model->arrival = k;
        }
    }
}

typedef struct {
    double taps;    // that the take decides, not what was expected of them
    double level;   // dB over the shape
} group;

/// What the taps from ..< to say about their level.
static group measure_group(const pb_model *model, const double *shape, int from, int to) {
    double found = 0, open = 0, shaped = 0, expected = 1e-30;
    for (int k = from; k < to; k++) {
        found += model->path[k] * model->path[k];
        open += model->draw[k] * model->draw[k];
        shaped += shape[k];
        expected += model->expected[k];
    }
    double all = to - from;
    double undecided = open / expected;
    // Less twice the scatter that a single draw has.
    double decided = all * (1 - undecided) - 2 * sqrt(2 * all) * undecided;
    decided = decided < 0 ? 0 : decided;
    double sure = decided / (decided + FEW_TAPS);
    double level = sure * decibels(found / shaped * all / fmax(decided, 1))
        + (1 - sure) * decibels((found + open) / shaped);
    return (group){decided, level};
}

/// How much of the playback is always taken to be left, from what is.
/// `scale`: the power of the path now.
static void set_share(pb_model *model, const pb_sums *sums, double scale) {
    for (int b = 0; b < PB_BANDS; b++) {
        double share = SHARE_AT_FIRST;
        if (sums->rest_weight[b] > 0) {
            share = SHARE_MARGIN * exp(sums->rest_log[b] / sums->rest_weight[b]) * model->scale / scale;
        }
        model->share[b] = clamp(share, SHARE_LEAST, SHARE_MOST);
    }
}

/// Expected powers of one input's taps: the shape, moved to the levels of the
/// groups, with straight lines in dB from the middle of one to the next.
/// `level`: of the whole path.
static void set_expected(const group groups[GROUPS], const int edges[GROUPS + 1], double level,
                         const double *shape, double *expected) {
    double height[GROUPS], middle[GROUPS];
    for (int g = 0; g < GROUPS; g++) {
        double taps = groups[g].taps;
        double change = g < FIRST_GROUP ? 0 : taps / (taps + DOUBT) * (groups[g].level - level);
        height[g] = level + clamp(change, -SWING, SWING);
        middle[g] = ((edges[g] > 1 ? edges[g] : 1) + edges[g + 1]) / 2.;
    }
    int g = 0;
    for (int k = 0; k < PB_TAPS; k++) {
        while (g < GROUPS - 2 && k > middle[g + 1]) g++;
        double way = clamp((k - middle[g]) / (middle[g + 1] - middle[g]), 0, 1);
        expected[k] = shape[k] * pow(10, (height[g] + way * (height[g + 1] - height[g])) / 10);
    }
}

/// Learns from a new path what is expected of the next one.
static void learn_expected(pb_model *model, const pb_sums *sums) {
    const int inputs = model_inputs(model);
    double *shape = doubles((size_t)inputs * PB_TAPS);
    set_shape(model->arrival, RISE, model->channels, model->level_inputs, shape);
    int edges[GROUPS + 1] = {0};
    for (int g = 1; g <= GROUPS; g++) {
        int edge = group_edges[g] + model->arrival;
        edges[g] = edge < 0 ? 0 : edge > PB_TAPS ? PB_TAPS : edge;
    }

    // The level of the whole path, over all groups of all inputs.
    group groups[MOST_INPUTS][GROUPS] = {{{0}}};
    double taps = LEVEL_TAPS, levels = LEVEL_TAPS * decibels(model->scale);
    for (int c = 0; c < inputs; c++) {
        for (int g = FIRST_GROUP; g < GROUPS; g++) {
            groups[c][g] = measure_group(model, shape, c * PB_TAPS + edges[g], c * PB_TAPS + edges[g + 1]);
            double say = fmin(groups[c][g].taps, MOST_GROUP_TAPS);
            taps += say;
            levels += say * groups[c][g].level;
        }
    }
    double level = levels / taps;
    double scale = pow(10, level / 10);
    set_share(model, sums, scale);
    model->scale = scale;
    for (int c = 0; c < inputs; c++) {
        set_expected(groups[c], edges, level, shape + c * PB_TAPS, model->expected + c * PB_TAPS);
    }
    free(shape);
}

/// Takes out of a path what it says about frequencies that nothing is learned
/// about: the used bins end at BINS. If the sound doesn't fit into the path's
/// time, as after the phone was moved, a path that explains it best would be
/// thousands of times too loud there, and nothing would object.
static void keep_to_the_known(solver *s, double *path) {
    const double hz = RATE / PATH_BLOCK, top = BINS * RATE / PB_FRAME, slope = 500;
    spectra one = spectra_create(1, PATH_BINS);
    for (int c = 0; c < s->inputs; c++, path += PB_TAPS) {
        memset(s->samples, 0, sizeof(float) * PATH_BLOCK);
        for (int k = 0; k < PB_TAPS; k++) s->samples[k] = (float)path[k];
        pb_fft_forward(s->plan->path, s->samples, one.re, one.im, s->scratch);
        for (int f = 0; f < PATH_BINS; f++) {
            float keep = (float)(0.5 + 0.5 * cos(PI * clamp((f * hz - top) / slope + 0.5, 0, 1)));
            one.re[f] *= keep;
            one.im[f] *= keep;
        }
        pb_fft_inverse(s->plan->path, one.re, one.im, s->samples, s->scratch);
        for (int k = 0; k < PB_TAPS; k++) path[k] = s->samples[k];
    }
    spectra_free(one);
}

void pb_solve_path(const pb_plan *plan, pb_model *model, const pb_sums *sums, int pass) {
    solver s;
    solver_open(&s, plan, sums, model->expected);
    find_path(&s, sums->pull, model->path);
    keep_to_the_known(&s, model->path);
    draw_error(&s, sums, pass + 1, model->draw);
    solver_close(&s);
    if (pass < 2) find_arrival(model);
    learn_expected(model, sums);
}

// MARK: The speaker and the volume

/// How much the speaker's gain changes with the level: mean square over the bands.
static double follow_strength(const pb_model *model) {
    double sum = 0;
    for (int k = 0; k < 2; k++) {
        for (int b = 0; b < PB_BANDS; b++) {
            double follow = model->follow[2 * k][b];
            sum += follow * follow * model->log_variance[k] / PB_BANDS;
        }
    }
    return sum;
}

void pb_model_widen(pb_model *model) {
    if (model->level_inputs || follow_strength(model) <= CHANGES_COLOUR) return;
    model->level_inputs = LEVEL_INPUTS;
    for (int c = model->channels; c < model_inputs(model); c++) {
        for (int k = 0; k < PB_TAPS; k++) {
            model->expected[c * PB_TAPS + k] = LEVEL_POWER * model->expected[k];
            model->path[c * PB_TAPS + k] = 0;
            model->draw[c * PB_TAPS + k] = 0;
        }
    }
}

void pb_solve_level(pb_model *model, const pb_sums *sums) {
    enum { ROUNDS = 10 };
    double *matrix = doubles(FOLLOWS * FOLLOWS);
    double *inverse = doubles(FOLLOWS * FOLLOWS);
    double target[FOLLOWS], found[FOLLOWS];
    for (int round = 0; round < ROUNDS; round++) {
        for (int i = 0; i < FOLLOWS; i++) {
            // The sums are about what is left with the gains so far.
            target[i] = sums->follow_target[i] / TIED_BINS;
            for (int j = 0; j < FOLLOWS; j++) {
                int is_lower = i / PB_BANDS >= j / PB_BANDS;
                double *entry = matrix + i * FOLLOWS + j;
                *entry = sums->follow_matrix[is_lower ? i * FOLLOWS + j : j * FOLLOWS + i] / TIED_BINS;
                target[i] += *entry * model->follow[j / PB_BANDS][j % PB_BANDS];
            }
            matrix[i * FOLLOWS + i] += 1 / model->follow_variance[i / PB_BANDS];
        }
        invert(FOLLOWS, matrix, inverse);
        for (int i = 0; i < FOLLOWS; i++) {
            found[i] = 0;
            for (int j = 0; j < FOLLOWS; j++) found[i] += inverse[i * FOLLOWS + j] * target[j];
        }
        // What is expected of each feature is learned from the take, too.
        for (int j = 0; j < FEATURES; j++) {
            double variance = 0;
            for (int i = j * PB_BANDS; i < (j + 1) * PB_BANDS; i++) {
                variance += found[i] * found[i] + inverse[i * FOLLOWS + i];
            }
            model->follow_variance[j] = clamp(variance / PB_BANDS, 1e-8, .3);
        }
    }
    for (int i = 0; i < FOLLOWS; i++) model->follow[i / PB_BANDS][i % PB_BANDS] = found[i];
    free(matrix);
    free(inverse);
}

int pb_choose_gains(pb_model *model, const pb_sums *sums) {
    int best = 0;
    for (int guess = 1; guess < PRIORS; guess++) {
        if (sums->evidence[guess] > sums->evidence[best]) best = guess;
    }
    // Notes that beat against the person's own look a little like a volume that
    // moves, so it has to be clear.
    double gain = sums->evidence[best] - sums->evidence[0];
    model->volume_prior = gain > VOLUME_MOVES * sums->volume_frames ? best : 0;
    return model->volume_prior != 0;
}

int pb_same_chord(const pb_sums *sums) {
    double alike = 0, power = 0;
    for (int f = BIN_300; f < BIN_8000; f++) {
        const double *steady = sums->steady[f];
        double both = sqrt(steady[2] * steady[3]);
        alike += sqrt(steady[0] * steady[0] + steady[1] * steady[1]);
        power += both;
    }
    double likeness = power > 0 ? alike / power : 0;
    double rest = sums->steady_power > 0 ? sums->steady_rest / sums->steady_power : 0;
    return likeness > STEADY_LIKENESS && rest > STEADY_REST;
}

// MARK: What is at stake

enum {
    /// A tone is as wide as this many bins to each side, and stands out from
    /// that many.
    TONE = 1,
    AROUND = 20,
    /// Thirds of an octave that are looked at, from STAKE_FROM Hz on.
    THIRDS = 24,
};
#define STAKE_FROM 90
/// With less than this left of the playback's power, hardly anyone plays.
#define HARDLY_ANYONE 0.01

/// Mean of the bins up to `reach` away from f. `up_to`: for each bin the sum of
/// all before it.
static double mean_around(const double *up_to, int f, int reach) {
    return (up_to[f + reach + 1] - up_to[f - reach]) / (2 * reach + 1);
}

static double *running_sum(const double *power) {
    double *up_to = doubles(BINS + 1);
    for (int f = 0; f < BINS; f++) up_to[f + 1] = up_to[f] + power[f];
    return up_to;
}

double pb_at_stake(const pb_sums *sums) {
    double *rest = running_sum(sums->rest_power);
    double *error = running_sum(sums->error_power);
    double *heard = running_sum(sums->heard_power);
    double stake = 0, all = 0, loud = 0;
    for (int third = 0; third < THIRDS; third++) {
        const double low = STAKE_FROM * pow(2, third / 3.0) * PB_FRAME / RATE;
        const double high = STAKE_FROM * pow(2, (third + 1) / 3.0) * PB_FRAME / RATE;
        const int from = (int)ceil(low);
        const int to = high < BINS - AROUND ? (int)ceil(high) : BINS - AROUND;
        if (to <= from) break;
        const double left = rest[to] - rest[from];
        if (left <= 0) continue;
        all += left;
        loud += heard[to] - heard[from];
        // Tones that are left where the playback has tones too, and the part of
        // them that the path being off could explain.
        double tones = 0, doubtful = 0;
        for (int f = from; f < to; f++) {
            double here = mean_around(rest, f, TONE);
            double tone = here - 2 * mean_around(rest, f, AROUND);
            double shared = (mean_around(heard, f, TONE) / (mean_around(heard, f, AROUND) + 1e-30) - 1) / 3;
            if (tone <= 0 || shared <= 0) continue;
            if (shared < 1) tone *= shared;
            double off = mean_around(error, f, TONE);
            tones += tone;
            doubtful += off < here ? tone * off / here : tone;
        }
        stake += tones * doubtful / left;
    }
    free(rest);
    free(error);
    free(heard);
    // What is left can't be mistaken for that much more playback.
    return all > HARDLY_ANYONE * loud ? stake / all : 0;
}

// MARK: Did the phone move?

void pb_path_pull(const pb_sums *sums, const pb_model *model, float *pull) {
    for (int k = 0; k < model->channels * PB_TAPS; k++) pull[k] = (float)(sums->pull[k] * sqrt(model->expected[k]));
}

double pb_moved(const float *pulls, int parts, int channels, int first, int *from) {
    const int length = channels * PB_TAPS;
    double *alike = doubles((size_t)parts * parts);
    double power = 1e-30;
    for (int i = 0; i < parts; i++) {
        for (int j = i; j < parts; j++) {
            double sum = 0;
            for (int c = 0; c < channels; c++) {
                const size_t tap = (size_t)c * PB_TAPS + first;
                sum += dot_floats(pulls + (size_t)i * length + tap, pulls + (size_t)j * length + tap, PB_TAPS - first);
            }
            alike[i * parts + j] = sum;
        }
        power += alike[i * parts + i] / parts;
    }
    double best = 0, contrast = 0;
    *from = 0;
    for (int at = 2; at <= parts - 2; at++) {
        // Only of two different parts: chance has nothing in common.
        double before = 0, after = 0, across = 0;
        for (int i = 0; i < parts; i++) {
            for (int j = i + 1; j < parts; j++) {
                double *sum = j < at ? &before : i >= at ? &after : &across;
                *sum += alike[i * parts + j];
            }
        }
        const double m = at, n = parts - at;
        double here = (before / (m * (m - 1) / 2) + after / (n * (n - 1) / 2) - 2 * across / (m * n)) / power;
        // With few parts on one side chance does more.
        if (here * m * n > best) {
            best = here * m * n;
            contrast = here;
            *from = at;
        }
    }
    free(alike);
    return contrast;
}

/// What counts as hardly any difference: this part of what a wrong moment costs.
#define SAME_CHANGE 0.02

int pb_middle_of_change(const float *before, const float *after, int count) {
    // sum[i]: what is left when it changes at i, compared to changing at 0.
    double *sum = zeroed((size_t)count + 1, sizeof(double));
    int at = 0;
    for (int i = 0; i < count; i++) {
        sum[i + 1] = sum[i] + (double)before[i] * before[i] - (double)after[i] * after[i];
        if (sum[i + 1] < sum[at]) at = i + 1;
    }
    double earlier = 0, later = 0;
    for (int i = 0; i < at; i++) earlier = fmax(earlier, sum[i] - sum[at]);
    for (int i = at; i <= count; i++) later = fmax(later, sum[i] - sum[at]);
    double most = sum[at] + SAME_CHANGE * fmin(earlier, later);
    int first = at, last = at;
    for (int i = at; i >= 0; i--) if (sum[i] <= most) first = i;
    for (int i = at; i <= count; i++) if (sum[i] <= most) last = i;
    free(sum);
    return first + (last - first) / 2;
}

void pb_changeover(const float *before, const float *after, int count, pb_change *change) {
    for (int i = 0; i < count; i++) {
        change->sum += (double)before[i] * before[i] - (double)after[i] * after[i];
        if (change->sum < change->least) {
            change->least = change->sum;
            change->at = change->seen + i + 1;
        }
    }
    change->seen += count;
}

// MARK: Taking it out

/// Adds to the heard playback what a volume that moves changes about it.
/// `at`: sample of the take that `heard` begins with.
static void add_volume(const pb_plan *plan, const float *gains, int knots, long long at, int length, float *heard) {
    const band_map *bands = &plan->short_bands;
    float *change = floats(length);
    float *frame = floats(SHORT);
    float *scratch = floats(2 * SHORT);
    spectra bins = spectra_create(1, SHORT_BINS);
    for (int from = SHORT_HOP; from + SHORT <= length; from += SHORT_HOP) {
        double knot = clamp((double)(at + from + SHORT / 2) / PB_HOP, 0, knots - 1);
        int before = (int)knot;
        int after = before + 1 < knots ? before + 1 : before;
        float way = (float)(knot - before);
        const float *gain0 = gains + (size_t)before * PB_BANDS;
        const float *gain1 = gains + (size_t)after * PB_BANDS;
        float gain[PB_BANDS];
        for (int b = 0; b < PB_BANDS; b++) gain[b] = gain0[b] * (1 - way) + gain1[b] * way;

        for (int i = 0; i < SHORT; i++) frame[i] = heard[from + i] * plan->hann[i];
        pb_fft_forward(plan->brief, frame, bins.re, bins.im, scratch);
        for (int f = 0; f < SHORT_BINS; f++) {
            int b = bands->band[f];
            float now = gain[b] * (1 - bands->upper[f]) + gain[b + 1] * bands->upper[f];
            bins.re[f] *= now;
            bins.im[f] *= now;
        }
        pb_fft_inverse(plan->brief, bins.re, bins.im, frame, scratch);
        for (int i = 0; i < SHORT; i++) change[from + i] += frame[i] * plan->hann[i];
    }
    for (int i = 0; i < length; i++) heard[i] += change[i];
    free(change);
    free(frame);
    free(scratch);
    spectra_free(bins);
}

void pb_render(const pb_plan *plan, const pb_model *model, const float *mic, const float *left, const float *right,
               long long at, int count, long long total, const float *gains, int knots, float *out) {
    const int inputs = model_inputs(model);
    const int samples = PB_BEFORE + count + PB_AFTER;
    float *input[MOST_INPUTS] = {0};
    for (int c = 0; c < inputs; c++) input[c] = floats(samples);
    play(plan, model, left, right, samples, at - PB_BEFORE, total, input, NULL);

    // One short frame more on both sides, for the volume.
    const int length = SHORT + count + SHORT;
    float *heard = floats(length);
    const float *from[MOST_INPUTS];
    for (int c = 0; c < inputs; c++) from[c] = input[c] + PB_BEFORE - SHORT - PB_TAPS;
    add_heard(plan, model->path, from, inputs, length, heard);
    if (gains) add_volume(plan, gains, knots, at - SHORT, length, heard);
    for (int i = 0; i < count; i++) out[i] = mic[i] - heard[SHORT + i];
    for (int c = 0; c < inputs; c++) free(input[c]);
    free(heard);
}

// MARK: Is it there, and how late?

enum {
    /// Samples that settle the filter before a delay is looked for.
    SCAN_WARMUP = 4096,
    /// Taps of the short path that is tried at each delay, every so many samples.
    TRIED_TAPS = 192,
    TRIED_STEP = 12,
    TRIED = (PB_DELAYS - TRIED_TAPS) / TRIED_STEP + 1,
    /// Delays within this many samples before and after the best one aren't wrong.
    NEARBY_BEFORE = 960,
    NEARBY_AFTER = 8000,
};
/// Samples in which such a path dies down.
#define TRIED_FADE 48.

/// Weighs the microphone by what is left of it, as a signal again, and adds up
/// the power of what is scanned. `playback`: with the microphone, if there were
/// no delay.
static float *weigh_for_scan(const pb_plan *plan, const pb_model *model, const float *mic, const float *rest,
                             const float *playback, int frames, const double *usable, double damp,
                             double *products, double power[2]) {
    const float damping = (float)damp;
    const float always = floor_in_bin(plan, model);
    workspace work = workspace_create();
    spectra heard = spectra_create(1, BINS);
    spectra played = spectra_create(1, BINS);
    float *weight = floats(BINS);
    float *signal = floats((size_t)(frames - 1) * PB_HOP + PB_FRAME);
    for (int t = 0; t < frames; t++) {
        // Where the microphone missed something, nothing is left and everything would count.
        if (usable[t] <= 0) continue;
        size_t start = (size_t)t * PB_HOP;
        frame_spectrum(plan, &work, rest + start, heard);
        find_power(heard, work.power);
        for (int round = 0; round < 2; round++) smooth(work.power, work.previous);
        frame_spectrum(plan, &work, playback + start, played);
        frame_spectrum(plan, &work, mic + start, heard);
        for (int f = LOWEST_BIN; f < BINS; f++) {
            float played_power = played.re[f] * played.re[f] + played.im[f] * played.im[f];
            work.power[f] += damping * played_power + always;
            weight[f] = (float)(1 / OVERLAP) / work.power[f];
            products[f] += weight[f] * played_power;
        }
        for (int f = BIN_600; f < BIN_8000; f++) {
            power[0] += heard.re[f] * heard.re[f] + heard.im[f] * heard.im[f];
            power[1] += played.re[f] * played.re[f] + played.im[f] * played.im[f];
        }
        add_weighed(plan, &work, heard, weight, signal + start);
    }
    workspace_free(&work);
    spectra_free(heard);
    spectra_free(played);
    free(weight);
    return signal;
}

void pb_scan(const pb_plan *plan, const pb_model *model, const float *mic, const float *rest,
             const float *left, const float *right, long long at, int frames, const double *usable,
             double damp, double *cross, double *spectrum, double power[2]) {
    const int length = (frames - 1) * PB_HOP + PB_FRAME;
    const int most = PB_DELAYS - 1;
    float *middle = floats(SCAN_WARMUP + most + length);
    take_channel(left, right, 0, model->lowest, SCAN_WARMUP + most + length, middle);
    const float *playback = middle + SCAN_WARMUP;
    const float *in_time = playback + most + PB_FIRST_DELAY;
    float *signal = weigh_for_scan(plan, model, mic, rest, in_time, frames, usable, damp, spectrum, power);

    float *block = floats(BLOCK);
    float *scratch = floats(2 * BLOCK);
    spectra early = spectra_create(1, BLOCK_BINS);
    spectra late = spectra_create(1, BLOCK_BINS);
    spectra sum = spectra_create(2, BLOCK_BINS);
    const int hop = BLOCK - PB_DELAYS;
    for (int from = 0; from < length; from += hop) {
        int samples = length - from < hop ? length - from : hop;
        block_spectrum(plan->block, playback + from, 0, most + samples, block, scratch, early);
        // Two halves of the take, which take turns every PB_HOP.
        for (int half = 0; half < 2; half++) {
            memset(block, 0, sizeof(float) * BLOCK);
            for (int k = 0; k < samples; k++) {
                if ((at + from + k) / PB_HOP % 2 == half) block[most + k] = signal[from + k];
            }
            pb_fft_forward(plan->block, block, late.re, late.im, scratch);
            add_correlation(nth(sum, half, BLOCK_BINS), early, late, BLOCK_BINS);
        }
    }
    for (int half = 0; half < 2; half++) {
        spectra one = nth(sum, half, BLOCK_BINS);
        pb_fft_inverse(plan->block, one.re, one.im, block, scratch);
        for (int k = 0; k < PB_DELAYS; k++) cross[half * PB_DELAYS + k] += block[k];
    }
    free(middle);
    free(signal);
    free(block);
    free(scratch);
    spectra_free(early);
    spectra_free(late);
    spectra_free(sum);
}

/// How the taps of a tried path depend on each other through the playback, times
/// the roots of what is expected of them.
static double *tried_dependence(const pb_plan *plan, const double *spectrum, const double root[TRIED_TAPS]) {
    double *matrix = doubles(TRIED_TAPS * TRIED_TAPS);
    spectra bins = spectra_create(1, PB_BINS);
    float *lags = floats(PB_FRAME);
    float *scratch = floats(2 * PB_FRAME);
    for (int f = 0; f < PB_BINS; f++) bins.re[f] = (float)spectrum[f];
    pb_fft_inverse(plan->frame, bins.re, bins.im, lags, scratch);
    for (int i = 0; i < TRIED_TAPS; i++) {
        for (int j = 0; j < TRIED_TAPS; j++) {
            matrix[i * TRIED_TAPS + j] = (double)lags[abs(i - j)] * PB_FRAME * root[i] * root[j];
        }
    }
    spectra_free(bins);
    free(lags);
    free(scratch);
    return matrix;
}

/// Inverse of the factor of 1 + half of `dependence` x scale: what half of the
/// take says about a path of that power. `factor`: room for it.
static void invert_half(const double *dependence, double scale, double *factor, double *inverse) {
    enum { n = TRIED_TAPS };
    for (int i = 0; i < n * n; i++) factor[i] = dependence[i] * scale / 2;
    // A little more on the diagonal, for what rounding does.
    for (int i = 0; i < n; i++) factor[i * n + i] = factor[i * n + i] * (1 + 1e-6) + 1;
    cholesky(n, factor, 1e-2);
    memset(inverse, 0, sizeof(double) * n * n);
    for (int c = 0; c < n; c++) {
        for (int i = c; i < n; i++) {
            double sum = i == c;
            for (int k = c; k < i; k++) sum -= factor[i * n + k] * inverse[k * n + c];
            inverse[i * n + c] = sum / factor[i * n + i];
        }
    }
}

/// The path that one half of the take finds. pull: what each tap would explain.
static void try_path(const double *restrict inverse, const double *restrict pull, double *restrict path) {
    double solved[TRIED_TAPS];
    for (int i = 0; i < TRIED_TAPS; i++) solved[i] = dot(inverse + i * TRIED_TAPS, pull, i + 1);
    memset(path, 0, sizeof(double) * TRIED_TAPS);
    for (int i = 0; i < TRIED_TAPS; i++) {
        const double *row = inverse + i * TRIED_TAPS;
        for (int j = 0; j <= i; j++) path[j] += row[j] * solved[i];
    }
}

/// How much likelier each half becomes with the path that the other one found.
/// `cross`: of the first half, from the tried delay on.
static double try_delay(const double *inverse, const double *cross, const double root[TRIED_TAPS], double scale) {
    double pull[2][TRIED_TAPS], path[2][TRIED_TAPS];
    for (int half = 0; half < 2; half++) {
        const double *own = cross + half * PB_DELAYS;
        for (int i = 0; i < TRIED_TAPS; i++) pull[half][i] = own[i] * root[i] * sqrt(scale);
        try_path(inverse, pull[half], path[half]);
    }
    double evidence = 0;
    for (int i = 0; i < TRIED_TAPS; i++) {
        evidence += pull[1][i] * path[0][i] + pull[0][i] * path[1][i]
            - .5 * path[0][i] * (pull[0][i] - path[0][i]) - .5 * path[1][i] * (pull[1][i] - path[1][i]);
    }
    return evidence;
}

/// The evidence for delays number from ..< to. `evidence`: for all of them.
static void try_delays(const pb_plan *plan, const double *cross, const double *spectrum, double power,
                       int from, int to, double *evidence) {
    double root[TRIED_TAPS], sum = 0;
    for (int i = 0; i < TRIED_TAPS; i++) {
        root[i] = exp(-i / TRIED_FADE);
        sum += root[i] * root[i];
    }
    for (int i = 0; i < TRIED_TAPS; i++) root[i] *= sqrt(power / sum);
    double *dependence = tried_dependence(plan, spectrum, root);
    double *factor = doubles(TRIED_TAPS * TRIED_TAPS);
    double *inverse = doubles(TRIED_TAPS * TRIED_TAPS);
    for (int k = from; k < to; k++) evidence[k] = -1e300;

    // The path may have less power than that: by 0, 10, 20 or 30 dB.
    for (int tens = 0; tens < 4; tens++) {
        double scale = pow(10, -tens);
        invert_half(dependence, scale, factor, inverse);
        for (int k = from; k < to; k++) {
            double now = try_delay(inverse, cross + k * TRIED_STEP, root, scale);
            if (now > evidence[k]) evidence[k] = now;
        }
    }
    free(dependence);
    free(factor);
    free(inverse);
}

pb_found pb_find_delay(const pb_plan *plan, const double *cross, const double *spectrum, double power) {
    double *evidence = doubles(TRIED);
    try_delays(plan, cross, spectrum, power, 0, TRIED, evidence);
    int best = 0;
    for (int k = 1; k < TRIED; k++) {
        if (evidence[k] > evidence[best]) best = k;
    }
    double elsewhere = -1e300;
    for (int k = 0; k < TRIED; k++) {
        int later = (k - best) * TRIED_STEP;
        int is_wrong = later < -NEARBY_BEFORE || later > NEARBY_AFTER;
        if (is_wrong && evidence[k] > elsewhere) elsewhere = evidence[k];
    }
    pb_found found = {best * TRIED_STEP + PB_FIRST_DELAY, evidence[best], elsewhere};
    free(evidence);
    return found;
}

double pb_clarity(const pb_plan *plan, const double *cross, const double *spectrum, double power, int delay) {
    const int at = (delay - PB_FIRST_DELAY) / TRIED_STEP;
    double *evidence = doubles(TRIED);
    double most = 0;
    for (int f = 0; f < PB_BINS; f++) most += spectrum[f] * power;
    try_delays(plan, cross, spectrum, power, at, at + 1, evidence);
    double clarity = evidence[at] / (most > 1e-30 ? most : 1e-30);
    free(evidence);
    return clarity;
}

/// With less than this part of the bins changed, a frame counts for less.
#define LEAST_CHANGED 0.02

/// Power of one frame, evened out over neighbouring bins.
static void smooth_power(const pb_plan *plan, workspace *work, const float *x, spectra bins, float *power) {
    frame_spectrum(plan, work, x, bins);
    find_power(bins, power);
    for (int round = 0; round < 2; round++) smooth(power, work->previous);
}

void pb_louder(const pb_plan *plan, const pb_model *model, const float *first, const float *second, int frames, double *louder) {
    const float always = floor_in_bin(plan, model);
    workspace work = workspace_create();
    spectra bins = spectra_create(1, BINS);
    float *difference = floats(PB_FRAME);
    float *before = floats(BINS), *after = floats(BINS), *between = floats(BINS);
    for (int t = 0; t < frames; t++) {
        const float *x = first + (size_t)t * PB_HOP, *y = second + (size_t)t * PB_HOP;
        for (int k = 0; k < PB_FRAME; k++) difference[k] = x[k] - y[k];
        smooth_power(plan, &work, x, bins, before);
        smooth_power(plan, &work, y, bins, after);
        smooth_power(plan, &work, difference, bins, between);
        double sum = 0, all = LEAST_CHANGED * (BIN_6000 - BIN_300);
        for (int f = BIN_300; f < BIN_6000; f++) {
            double weight = between[f] / (between[f] + before[f] + always);
            sum += weight * log10((after[f] + always) / (before[f] + always));
            all += weight;
        }
        louder[t] = 10 * sum / all;
    }
    free(difference);
    free(before);
    free(after);
    free(between);
    spectra_free(bins);
    workspace_free(&work);
}
