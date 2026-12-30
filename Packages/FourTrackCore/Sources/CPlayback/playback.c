#include "playback.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define F (PB_FRAME / 2 + 1)
#define REFS 4
#define COLS PB_SIZE
#define PAIRS (COLS * (COLS + 1) / 2)
#define LCOLS 4
#define LPAIRS (LCOLS * (LCOLS + 1) / 2)
#define TILE 128
#define RATE 48000.0
#define PI 3.14159265358979323846

/// The playback signals the microphone is explained with, and how many frames
/// late: the middle, the side, and the middle scaled by its level as a whole
/// and per band, for a speaker that turns itself down when it gets loud. The
/// most important first: a short take only gets the first few.
static const int col_ref[COLS] = {0, 0, 0, 0, 1, 2, 3, 0, 1, 2, 3};
static const int col_lag[COLS] = {0, 1, -1, 2, 0, 0, 0, 3, 1, 1, 1};

static void *zeroed(size_t count, size_t size) {
    void *p = calloc(count, size);
    if (!p) abort();
    return p;
}
static float *floats(size_t count) { return zeroed(count, sizeof(float)); }
static double *doubles(size_t count) { return zeroed(count, sizeof(double)); }

// MARK: Fourier transform

struct pb_fft {
    int n, m;
    float *cr, *ci; // exp(-2 pi i k / m)
    float *hr, *hi; // exp(-2 pi i k / n)
};

pb_fft *pb_fft_create(int n) {
    pb_fft *f = zeroed(1, sizeof *f);
    f->n = n;
    f->m = n / 2;
    f->cr = floats(f->m); f->ci = floats(f->m);
    f->hr = floats(f->m); f->hi = floats(f->m);
    for (int k = 0; k < f->m; k++) {
        f->cr[k] = (float)cos(-2 * PI * k / f->m); f->ci[k] = (float)sin(-2 * PI * k / f->m);
        f->hr[k] = (float)cos(-2 * PI * k / n); f->hi[k] = (float)sin(-2 * PI * k / n);
    }
    return f;
}

void pb_fft_destroy(pb_fft *f) {
    if (!f) return;
    free(f->cr); free(f->ci); free(f->hr); free(f->hi); free(f);
}

/// Complex transform of length m (Stockham, radix 4). The input is
/// overwritten; returns 1 if the result is in the second pair of buffers.
static int complex_forward(const pb_fft *f, float *restrict ar, float *restrict ai, float *restrict br, float *restrict bi) {
    float *xr = ar, *xi = ai, *yr = br, *yi = bi;
    int swapped = 0;
    for (int n = f->m, s = 1; n > 1;) {
        int step = f->m / n;
        if (n % 4 == 0) {
            int m = n / 4;
            for (int p = 0; p < m; p++) {
                float w1r = f->cr[p * step], w1i = f->ci[p * step];
                float w2r = f->cr[2 * p * step], w2i = f->ci[2 * p * step];
                float w3r = f->cr[3 * p * step], w3i = f->ci[3 * p * step];
                const float *restrict r0 = xr + s * p, *restrict r1 = r0 + s * m, *restrict r2 = r1 + s * m, *restrict r3 = r2 + s * m;
                const float *restrict i0 = xi + s * p, *restrict i1 = i0 + s * m, *restrict i2 = i1 + s * m, *restrict i3 = i2 + s * m;
                float *restrict o0 = yr + 4 * s * p, *restrict o1 = o0 + s, *restrict o2 = o1 + s, *restrict o3 = o2 + s;
                float *restrict q0 = yi + 4 * s * p, *restrict q1 = q0 + s, *restrict q2 = q1 + s, *restrict q3 = q2 + s;
                for (int q = 0; q < s; q++) {
                    float pr = r0[q] + r2[q], pi = i0[q] + i2[q], mr = r0[q] - r2[q], mi = i0[q] - i2[q];
                    float sr = r1[q] + r3[q], si = i1[q] + i3[q], dr = r1[q] - r3[q], di = i1[q] - i3[q];
                    float ar1 = mr + di, ai1 = mi - dr, ar3 = mr - di, ai3 = mi + dr, ar2 = pr - sr, ai2 = pi - si;
                    o0[q] = pr + sr; q0[q] = pi + si;
                    o1[q] = ar1 * w1r - ai1 * w1i; q1[q] = ar1 * w1i + ai1 * w1r;
                    o2[q] = ar2 * w2r - ai2 * w2i; q2[q] = ar2 * w2i + ai2 * w2r;
                    o3[q] = ar3 * w3r - ai3 * w3i; q3[q] = ar3 * w3i + ai3 * w3r;
                }
            }
            n /= 4; s *= 4;
        } else {
            for (int q = 0; q < s; q++) {
                float r = xr[q], i = xi[q], r2 = xr[q + s], i2 = xi[q + s];
                yr[q] = r + r2; yi[q] = i + i2; yr[q + s] = r - r2; yi[q + s] = i - i2;
            }
            n /= 2; s *= 2;
        }
        float *t = xr; xr = yr; yr = t;
        t = xi; xi = yi; yi = t;
        swapped = !swapped;
    }
    return swapped;
}

void pb_fft_forward(const pb_fft *f, const float *x, float *re, float *im, float *scratch) {
    int m = f->m;
    float *ar = scratch, *ai = ar + m, *br = ai + m, *bi = br + m;
    for (int k = 0; k < m; k++) { ar[k] = x[2 * k]; ai[k] = x[2 * k + 1]; }
    if (complex_forward(f, ar, ai, br, bi)) { ar = br; ai = bi; }
    re[0] = ar[0] + ai[0]; im[0] = 0;
    re[m] = ar[0] - ai[0]; im[m] = 0;
    for (int k = 1; k < m; k++) {
        float er = 0.5f * (ar[k] + ar[m - k]), ei = 0.5f * (ai[k] - ai[m - k]);
        float or = 0.5f * (ai[k] + ai[m - k]), oi = 0.5f * (ar[m - k] - ar[k]);
        re[k] = er + or * f->hr[k] - oi * f->hi[k];
        im[k] = ei + or * f->hi[k] + oi * f->hr[k];
    }
}

void pb_fft_inverse(const pb_fft *f, const float *re, const float *im, float *x, float *scratch) {
    int m = f->m;
    float *ar = scratch, *ai = ar + m, *br = ai + m, *bi = br + m;
    for (int k = 0; k < m; k++) {
        float er = 0.5f * (re[k] + re[m - k]), ei = 0.5f * (im[k] - im[m - k]);
        float dr = 0.5f * (re[k] - re[m - k]), di = 0.5f * (im[k] + im[m - k]);
        float or = dr * f->hr[k] + di * f->hi[k], oi = di * f->hr[k] - dr * f->hi[k];
        // Conjugated, so the forward transform does the inverse.
        ar[k] = er - oi; ai[k] = -(ei + or);
    }
    if (complex_forward(f, ar, ai, br, bi)) { ar = br; ai = bi; }
    float scale = 1.0f / m;
    for (int k = 0; k < m; k++) { x[2 * k] = ar[k] * scale; x[2 * k + 1] = -ai[k] * scale; }
}

// MARK: Model

struct pb_model {
    double levels[1 + PB_BANDS];
    int solved, cols;
    float *gr, *gi;  // COLS x F
    float *floor;    // F: keeps a silent moment from counting endlessly
};

pb_model *pb_model_create(void) {
    pb_model *m = zeroed(1, sizeof *m);
    m->gr = floats((size_t)COLS * F); m->gi = floats((size_t)COLS * F); m->floor = floats(F);
    m->cols = COLS;
    return m;
}

void pb_model_destroy(pb_model *m) {
    if (!m) return;
    free(m->gr); free(m->gi); free(m->floor); free(m);
}

void pb_model_set_size(pb_model *m, int size) { m->cols = size < 1 ? 1 : size > COLS ? COLS : size; }

void pb_model_set_levels(pb_model *m, const double means[1 + PB_BANDS]) { memcpy(m->levels, means, sizeof m->levels); }

// MARK: Playback signals

/// Natural logarithm, within 0.0002.
static inline float fast_log(float x) {
    union { float f; unsigned int i; } u = {x};
    float e = (float)((int)(u.i >> 23) - 127);
    u.i = (u.i & 0x7fffff) | 0x3f800000;
    float t = (u.f - 1) / (u.f + 1), t2 = t * t;
    return 0.69314718f * e + 2 * t * (1 + t2 * (0.33333333f + t2 * (0.2f + t2 * 0.14285714f)));
}

typedef struct { float a, b; } two_pole;

/// Splits a sample into bands that add up to it again.
static const double cuts[PB_BANDS - 1] = {400, 1200, 3000, 7000};

typedef struct {
    float k[PB_BANDS - 1], follow;
    two_pole low[PB_BANDS - 1];
    float level[1 + PB_BANDS];
} splitter;

static void splitter_init(splitter *s) {
    memset(s, 0, sizeof *s);
    for (int b = 0; b < PB_BANDS - 1; b++) s->k[b] = (float)(1 - exp(-2 * PI * cuts[b] / RATE));
    s->follow = (float)(1 - exp(-1 / (0.020 * RATE)));
}

static inline void splitter_step(splitter *s, float x, float band[PB_BANDS]) {
    float rest = x + 1e-15f; // never so small that the arithmetic slows down
    for (int b = 0; b < PB_BANDS - 1; b++) {
        two_pole *p = &s->low[b];
        p->a += s->k[b] * (rest - p->a);
        p->b += s->k[b] * (p->a - p->b);
        band[b] = p->b;
        rest -= p->b;
    }
    band[PB_BANDS - 1] = rest;
}

void pb_measure(const float *left, const float *right, int warmup, int count, double sums[1 + PB_BANDS], float *peak) {
    splitter s;
    splitter_init(&s);
    double total[1 + PB_BANDS] = {0};
    float top = 0, band[PB_BANDS];
    for (int i = 0; i < warmup + count; i++) {
        float mid = 0.5f * (left[i] + right[i]);
        splitter_step(&s, mid, band);
        if (i < warmup) continue;
        total[0] += (double)mid * mid;
        for (int b = 0; b < PB_BANDS; b++) total[1 + b] += (double)band[b] * band[b];
        float a = fmaxf(fabsf(left[i]), fabsf(right[i]));
        if (a > top) top = a;
    }
    for (int k = 0; k <= PB_BANDS; k++) sums[k] = total[k];
    *peak = top;
}

/// How loud it is right now compared to the whole take, in tenfold steps.
static inline float relative_level(float *state, float follow, float x, float mean, float least) {
    *state += follow * (x * x - *state);
    float l = fast_log((*state + least * mean + 1e-20f) / (mean + 1e-20f)) * (1 / 2.3f);
    return l < -3 ? -3 : l > 1.5f ? 1.5f : l;
}

static void references(const pb_model *m, const float *left, const float *right, int warmup, int count, float *out[REFS]) {
    splitter s;
    splitter_init(&s);
    float mean[1 + PB_BANDS], band[PB_BANDS];
    for (int k = 0; k <= PB_BANDS; k++) mean[k] = (float)m->levels[k];
    for (int i = 0; i < warmup + count; i++) {
        float mid = 0.5f * (left[i] + right[i]);
        splitter_step(&s, mid, band);
        float whole = mid * relative_level(&s.level[0], s.follow, mid, mean[0], 1e-6f), bands = 0;
        for (int b = 0; b < PB_BANDS; b++) bands += band[b] * relative_level(&s.level[1 + b], s.follow, band[b], mean[1 + b], 1e-4f);
        int k = i - warmup;
        if (k < 0) continue;
        out[0][k] = mid;
        out[1][k] = 0.5f * (left[i] - right[i]);
        out[2][k] = whole;
        out[3][k] = bands;
    }
}

// MARK: Work

struct pb_work {
    int max_frames, frames;
    pb_fft *fft;
    float *window, *scratch, *frame;
    float *time[REFS];
    float *sr[REFS], *si[REFS];   // (frames + BEFORE + AFTER) x F
    float *yr, *yi;               // (frames + 2) x F, from one frame early
    unsigned char *gap;           // frames + 2: the microphone delivered nothing for a moment
    float *er, *ei;               // (frames + 2) x F: the playback heard
    float *power;                 // (frames + 2) x F
    float *weight;                // frames x F
};

pb_work *pb_work_create(int max_frames) {
    pb_work *w = zeroed(1, sizeof *w);
    size_t n = max_frames;
    w->max_frames = max_frames;
    w->fft = pb_fft_create(PB_FRAME);
    w->window = floats(PB_FRAME); w->scratch = floats(2 * PB_FRAME); w->frame = floats(PB_FRAME);
    for (int i = 0; i < PB_FRAME; i++) w->window[i] = (float)sin(PI * i / PB_FRAME);
    size_t refs = n + PB_BEFORE + PB_AFTER;
    for (int r = 0; r < REFS; r++) {
        w->time[r] = floats((refs - 1) * PB_HOP + PB_FRAME);
        w->sr[r] = floats(refs * F); w->si[r] = floats(refs * F);
    }
    w->yr = floats((n + 2) * F); w->yi = floats((n + 2) * F); w->gap = zeroed(n + 2, 1);
    w->er = floats((n + 2) * F); w->ei = floats((n + 2) * F);
    w->power = floats((n + 2) * F); w->weight = floats(n * F);
    return w;
}

void pb_work_destroy(pb_work *w) {
    if (!w) return;
    pb_fft_destroy(w->fft);
    free(w->window); free(w->scratch); free(w->frame);
    for (int r = 0; r < REFS; r++) { free(w->time[r]); free(w->sr[r]); free(w->si[r]); }
    free(w->yr); free(w->yi); free(w->gap); free(w->er); free(w->ei); free(w->power); free(w->weight);
    free(w);
}

static void transform(pb_work *w, const float *x, float *re, float *im) {
    for (int i = 0; i < PB_FRAME; i++) w->frame[i] = x[i] * w->window[i];
    pb_fft_forward(w->fft, w->frame, re, im, w->scratch);
}

/// A real microphone is never exactly silent for 5 ms: something is missing.
static int has_gap(const float *x) {
    int run = 0;
    for (int i = 0; i < PB_FRAME; i++) {
        run = x[i] == 0 ? run + 1 : 0;
        if (run >= 240) return 1;
    }
    return 0;
}

void pb_load_mic(pb_work *w, const float *mic, int frames) {
    w->frames = frames;
    for (int t = 0; t < frames + 2; t++) {
        const float *x = mic + (size_t)t * PB_HOP;
        transform(w, x, w->yr + (size_t)t * F, w->yi + (size_t)t * F);
        w->gap[t] = (unsigned char)has_gap(x);
    }
}

void pb_load(pb_work *w, const pb_model *m, const float *mic, const float *left, const float *right, int frames) {
    pb_load_mic(w, mic, frames);
    int refs = frames + PB_BEFORE + PB_AFTER;
    references(m, left, right, PB_WARMUP, (refs - 1) * PB_HOP + PB_FRAME, w->time);
    for (int r = 0; r < REFS; r++)
        for (int t = 0; t < refs; t++)
            transform(w, w->time[r] + (size_t)t * PB_HOP, w->sr[r] + (size_t)t * F, w->si[r] + (size_t)t * F);
}

/// Column `c` of frame `t`, which may be one before the first or one after the last.
static inline size_t column(int c, int t) { return (size_t)(t - col_lag[c] + PB_BEFORE) * F; }

/// The playback in every loaded frame according to the model.
static void explain(pb_work *w, const pb_model *m) {
    for (int t = -1; t <= w->frames; t++) {
        float *restrict er = w->er + (size_t)(t + 1) * F, *restrict ei = w->ei + (size_t)(t + 1) * F;
        memset(er, 0, F * sizeof(float)); memset(ei, 0, F * sizeof(float));
        if (!m->solved) continue;
        for (int c = 0; c < m->cols; c++) {
            const float *restrict ar = w->sr[col_ref[c]] + column(c, t), *restrict ai = w->si[col_ref[c]] + column(c, t);
            const float *restrict gr = m->gr + (size_t)c * F, *restrict gi = m->gi + (size_t)c * F;
            for (int f = 0; f < F; f++) {
                er[f] += ar[f] * gr[f] - ai[f] * gi[f];
                ei[f] += ar[f] * gi[f] + ai[f] * gr[f];
            }
        }
    }
}

/// How much each spot counts: little where the person is loud, because there
/// the playback can't be made out. `er`, `ei`: the playback, (frames + 2) x F.
static void weigh(pb_work *w, const pb_model *m, const float *er, const float *ei) {
    int n = w->frames;
    for (int t = 0; t < n + 2; t++) {
        const float *yr = w->yr + (size_t)t * F, *yi = w->yi + (size_t)t * F;
        const float *pr = er + (size_t)t * F, *pi = ei + (size_t)t * F;
        float *restrict p = w->power + (size_t)t * F;
        for (int f = 0; f < F; f++) { float r = yr[f] - pr[f], i = yi[f] - pi[f]; p[f] = r * r + i * i; }
    }
    for (int t = 0; t < n; t++) {
        const float *a = w->power + (size_t)t * F, *b = a + F, *c = b + F;
        float *restrict o = w->weight + (size_t)t * F;
        for (int f = 0; f < F; f++) {
            int lo = f > 0 ? f - 1 : f + 1, hi = f < F - 1 ? f + 1 : f - 1;
            float p = (a[f] + b[f] + c[f] + a[lo] + b[lo] + c[lo] + a[hi] + b[hi] + c[hi]) * (1.0f / 9);
            o[f] = 1 / (p + m->floor[f] + 1e-10f);
        }
    }
}

// MARK: Equations

struct pb_sums {
    double *gr, *gi, *br, *bi; // PAIRS x F, COLS x F
    double *lr, *li;           // LPAIRS x F, for the correction per stretch
    double *power;             // F
    double frames;
};

pb_sums *pb_sums_create(void) {
    pb_sums *s = zeroed(1, sizeof *s);
    s->gr = doubles((size_t)PAIRS * F); s->gi = doubles((size_t)PAIRS * F);
    s->br = doubles((size_t)COLS * F); s->bi = doubles((size_t)COLS * F);
    s->lr = doubles((size_t)LPAIRS * F); s->li = doubles((size_t)LPAIRS * F);
    s->power = doubles(F);
    return s;
}

void pb_sums_destroy(pb_sums *s) {
    if (!s) return;
    free(s->gr); free(s->gi); free(s->br); free(s->bi); free(s->lr); free(s->li); free(s->power); free(s);
}

void pb_sums_clear(pb_sums *s) {
    memset(s->gr, 0, sizeof(double) * PAIRS * F); memset(s->gi, 0, sizeof(double) * PAIRS * F);
    memset(s->br, 0, sizeof(double) * COLS * F); memset(s->bi, 0, sizeof(double) * COLS * F);
    memset(s->lr, 0, sizeof(double) * LPAIRS * F); memset(s->li, 0, sizeof(double) * LPAIRS * F);
    memset(s->power, 0, sizeof(double) * F);
    s->frames = 0;
}

static void add(double *restrict to, const double *restrict from, size_t n) { for (size_t i = 0; i < n; i++) to[i] += from[i]; }

void pb_sums_add(pb_sums *to, const pb_sums *from) {
    add(to->gr, from->gr, (size_t)PAIRS * F); add(to->gi, from->gi, (size_t)PAIRS * F);
    add(to->br, from->br, (size_t)COLS * F); add(to->bi, from->bi, (size_t)COLS * F);
    add(to->lr, from->lr, (size_t)LPAIRS * F); add(to->li, from->li, (size_t)LPAIRS * F);
    add(to->power, from->power, F);
    to->frames += from->frames;
}

void pb_add_power(const pb_work *w, pb_sums *s) {
    for (int t = 0; t < w->frames; t++) {
        if (w->gap[t + 1]) continue;
        const float *yr = w->yr + (size_t)(t + 1) * F, *yi = w->yi + (size_t)(t + 1) * F;
        for (int f = 0; f < F; f++) s->power[f] += (double)(yr[f] * yr[f] + yi[f] * yi[f]);
        s->frames += 1;
    }
}

void pb_model_set_power(pb_model *m, const pb_sums *s) {
    for (int f = 0; f < F; f++) m->floor[f] = s->frames > 0 ? (float)(1e-3 * s->power[f] / s->frames) : 0;
}

/// Adds w * conj(a_i) * a_j and w * conj(a_i) * y for a set of frames.
static void equations(int cols, int frames, const float **ar, const float **ai, const float **yr, const float **yi, const float **wt,
                      double *gr, double *gi, double *br, double *bi) {
    float tr[PAIRS][TILE], ti[PAIRS][TILE], ur[COLS][TILE], ui[COLS][TILE], wr[TILE], wi[TILE];
    int pairs = cols * (cols + 1) / 2;
    for (int f0 = 0; f0 < F; f0 += TILE) {
        int n = F - f0 < TILE ? F - f0 : TILE;
        memset(tr, 0, sizeof(float) * TILE * pairs); memset(ti, 0, sizeof(float) * TILE * pairs);
        memset(ur, 0, sizeof(float) * TILE * cols); memset(ui, 0, sizeof(float) * TILE * cols);
        for (int t = 0; t < frames; t++) {
            const float *restrict w = wt[t] + f0, *restrict y1 = yr[t] + f0, *restrict y2 = yi[t] + f0;
            for (int i = 0, k = 0; i < cols; i++) {
                const float *restrict r = ar[t * cols + i] + f0, *restrict m = ai[t * cols + i] + f0;
                for (int f = 0; f < n; f++) { wr[f] = w[f] * r[f]; wi[f] = w[f] * m[f]; }
                for (int f = 0; f < n; f++) {
                    ur[i][f] += wr[f] * y1[f] + wi[f] * y2[f];
                    ui[i][f] += wr[f] * y2[f] - wi[f] * y1[f];
                }
                for (int j = i; j < cols; j++, k++) {
                    const float *restrict r2 = ar[t * cols + j] + f0, *restrict m2 = ai[t * cols + j] + f0;
                    float *restrict a = tr[k], *restrict b = ti[k];
                    for (int f = 0; f < n; f++) {
                        a[f] += wr[f] * r2[f] + wi[f] * m2[f];
                        b[f] += wr[f] * m2[f] - wi[f] * r2[f];
                    }
                }
            }
        }
        for (int k = 0; k < pairs; k++)
            for (int f = 0; f < n; f++) { gr[(size_t)k * F + f0 + f] += tr[k][f]; gi[(size_t)k * F + f0 + f] += ti[k][f]; }
        if (br)
            for (int i = 0; i < cols; i++)
                for (int f = 0; f < n; f++) { br[(size_t)i * F + f0 + f] += ur[i][f]; bi[(size_t)i * F + f0 + f] += ui[i][f]; }
    }
}

/// Solves a positive definite system (upper triangle in `r`, `i`, row by row)
/// by Cholesky. The answer replaces `br`, `bi`.
static void solve(int n, double *r, double *i, double *br, double *bi, double ridge) {
    double lr[COLS][COLS], li[COLS][COLS], trace = 0;
    int start[COLS];
    for (int a = 0, k = 0; a < n; k += n - a, a++) { start[a] = k - a; trace += r[k]; }
    double lift = ridge * trace / n + 1e-9;
    for (int a = 0; a < n; a++) {
        double d = r[start[a] + a] + lift;
        for (int k = 0; k < a; k++) d -= lr[a][k] * lr[a][k] + li[a][k] * li[a][k];
        d = d > lift * 1e-3 ? sqrt(d) : sqrt(lift * 1e-3);
        lr[a][a] = d; li[a][a] = 0;
        for (int b = a + 1; b < n; b++) {
            double sr = r[start[a] + b], si = -i[start[a] + b];
            for (int k = 0; k < a; k++) {
                sr -= lr[b][k] * lr[a][k] + li[b][k] * li[a][k];
                si -= li[b][k] * lr[a][k] - lr[b][k] * li[a][k];
            }
            lr[b][a] = sr / d; li[b][a] = si / d;
        }
    }
    for (int a = 0; a < n; a++) {
        double sr = br[a], si = bi[a];
        for (int k = 0; k < a; k++) { sr -= lr[a][k] * br[k] - li[a][k] * bi[k]; si -= lr[a][k] * bi[k] + li[a][k] * br[k]; }
        br[a] = sr / lr[a][a]; bi[a] = si / lr[a][a];
    }
    for (int a = n - 1; a >= 0; a--) {
        double sr = br[a], si = bi[a];
        for (int k = a + 1; k < n; k++) { sr -= lr[k][a] * br[k] + li[k][a] * bi[k]; si -= lr[k][a] * bi[k] - li[k][a] * br[k]; }
        br[a] = sr / lr[a][a]; bi[a] = si / lr[a][a];
    }
}

typedef struct { const float **ar, **ai, **yr, **yi, **w; } rows;
static rows rows_create(int frames, int cols) {
    rows r = {zeroed((size_t)frames * cols, sizeof(float *)), zeroed((size_t)frames * cols, sizeof(float *)),
              zeroed(frames, sizeof(float *)), zeroed(frames, sizeof(float *)), zeroed(frames, sizeof(float *))};
    return r;
}
static void rows_destroy(rows r) { free(r.ar); free(r.ai); free(r.yr); free(r.yi); free(r.w); }

/// The correction per stretch works on the playback the model expects, and on
/// the plain playback one frame early, on time and late.
static void local_columns(const pb_work *w, int t, const float **ar, const float **ai) {
    ar[0] = w->er + (size_t)(t + 1) * F; ai[0] = w->ei + (size_t)(t + 1) * F;
    for (int k = 0; k < 3; k++) {
        size_t at = (size_t)(t - (k - 1) + PB_BEFORE) * F;
        ar[1 + k] = w->sr[0] + at; ai[1 + k] = w->si[0] + at;
    }
}

void pb_learn(pb_work *w, const pb_model *m, const unsigned char *usable, pb_sums *s) {
    explain(w, m);
    weigh(w, m, w->er, w->ei);
    int cols = m->cols;
    rows r = rows_create(w->frames, cols), l = rows_create(w->frames, LCOLS);
    int n = 0;
    for (int t = 0; t < w->frames; t++) {
        if (!usable[t] || w->gap[t + 1]) continue;
        for (int c = 0; c < cols; c++) { r.ar[n * cols + c] = w->sr[col_ref[c]] + column(c, t); r.ai[n * cols + c] = w->si[col_ref[c]] + column(c, t); }
        local_columns(w, t, l.ar + n * LCOLS, l.ai + n * LCOLS);
        r.yr[n] = l.yr[n] = w->yr + (size_t)(t + 1) * F;
        r.yi[n] = l.yi[n] = w->yi + (size_t)(t + 1) * F;
        r.w[n] = l.w[n] = w->weight + (size_t)t * F;
        n++;
    }
    equations(cols, n, r.ar, r.ai, r.yr, r.yi, r.w, s->gr, s->gi, s->br, s->bi);
    if (m->solved) equations(LCOLS, n, l.ar, l.ai, l.yr, l.yi, l.w, s->lr, s->li, NULL, NULL);
    s->frames += n;
    rows_destroy(r); rows_destroy(l);
}

void pb_model_solve(pb_model *m, const pb_sums *s) {
    for (int f = 0; f < F; f++) {
        double r[PAIRS], i[PAIRS], br[COLS], bi[COLS];
        for (int k = 0; k < m->cols * (m->cols + 1) / 2; k++) { r[k] = s->gr[(size_t)k * F + f]; i[k] = s->gi[(size_t)k * F + f]; }
        for (int c = 0; c < m->cols; c++) { br[c] = s->br[(size_t)c * F + f]; bi[c] = s->bi[(size_t)c * F + f]; }
        solve(m->cols, r, i, br, bi, 1e-4);
        for (int c = 0; c < m->cols; c++) { m->gr[(size_t)c * F + f] = (float)br[c]; m->gi[(size_t)c * F + f] = (float)bi[c]; }
    }
    m->solved = 1;
}

// MARK: Correction per stretch

#define CHOICES 3
#define AS_IS CHOICES
#define NONE (CHOICES + 1)
#define VERDICTS 9
/// How strongly the correction is held to the whole take's model.
static const double hold[CHOICES] = {0.01, 0.15, 2};
static const double verdict_edges[VERDICTS - 1] = {300, 700, 1200, 2000, 3200, 5000, 8000, 12000};

typedef struct { double *gr, *gi, *br, *bi; } local_sums;

static void solve_local(int f, double strength, const local_sums *a, const local_sums *b, const pb_sums *s, float cr[LCOLS], float ci[LCOLS]) {
    double r[LPAIRS], i[LPAIRS], br[LCOLS], bi[LCOLS], own = 0, whole = 0;
    // Relative to what this stretch has to say: after a change of volume it
    // counts for little in the sums of the whole take.
    for (int c = 0, k = 0; c < LCOLS; k += LCOLS - c, c++) {
        size_t at = (size_t)k * F + f;
        own += a->gr[at] + (b ? b->gr[at] : 0);
        whole += s->lr[at];
    }
    double share = whole > 0 ? own / whole : 0;
    for (int k = 0; k < LPAIRS; k++) {
        size_t at = (size_t)k * F + f;
        double pr = strength * share * s->lr[at], pi = strength * share * s->li[at];
        r[k] = a->gr[at] + (b ? b->gr[at] : 0) + pr;
        i[k] = a->gi[at] + (b ? b->gi[at] : 0) + pi;
        // The first row's conjugate is the pull towards "the model is right".
        if (k < LCOLS) { br[k] = pr; bi[k] = -pi; }
    }
    for (int c = 0; c < LCOLS; c++) {
        size_t at = (size_t)c * F + f;
        br[c] += a->br[at] + (b ? b->br[at] : 0);
        bi[c] += a->bi[at] + (b ? b->bi[at] : 0);
    }
    solve(LCOLS, r, i, br, bi, 1e-6);
    for (int c = 0; c < LCOLS; c++) { cr[c] = (float)br[c]; ci[c] = (float)bi[c]; }
}

/// Weighted error per frequency of `c` (LCOLS x F) over the frames in `r`.
static void local_error(const rows *r, int n, const float *cr, const float *ci, double *error) {
    float pr[TILE], pi[TILE], e[TILE];
    for (int f0 = 0; f0 < F; f0 += TILE) {
        int m = F - f0 < TILE ? F - f0 : TILE;
        memset(e, 0, sizeof e);
        for (int t = 0; t < n; t++) {
            const float *restrict y1 = r->yr[t] + f0, *restrict y2 = r->yi[t] + f0, *restrict w = r->w[t] + f0;
            for (int f = 0; f < m; f++) { pr[f] = y1[f]; pi[f] = y2[f]; }
            for (int c = 0; cr && c < LCOLS; c++) {
                const float *restrict a = r->ar[t * LCOLS + c] + f0, *restrict b = r->ai[t * LCOLS + c] + f0;
                const float *restrict g = cr + (size_t)c * F + f0, *restrict h = ci + (size_t)c * F + f0;
                for (int f = 0; f < m; f++) { pr[f] -= a[f] * g[f] - b[f] * h[f]; pi[f] -= a[f] * h[f] + b[f] * g[f]; }
            }
            for (int f = 0; f < m; f++) e[f] += w[f] * (pr[f] * pr[f] + pi[f] * pi[f]);
        }
        for (int f = 0; f < m; f++) error[f0 + f] += e[f];
    }
}

static void adapt(pb_work *w, const pb_model *m, const pb_sums *s, const unsigned char *usable, float *cr, float *ci) {
    int frames = w->frames, n[2] = {0, 0};
    unsigned char verdict[F];
    for (int f = 0, v = 0; f < F; f++) {
        while (v < VERDICTS - 1 && f * RATE / PB_FRAME >= verdict_edges[v]) v++;
        verdict[f] = (unsigned char)v;
    }
    // Two halves, taking turns every half second: each checks what the other learned.
    rows r[2] = {rows_create(frames, LCOLS), rows_create(frames, LCOLS)};
    local_sums l[2];
    for (int h = 0; h < 2; h++) {
        l[h].gr = doubles((size_t)LPAIRS * F); l[h].gi = doubles((size_t)LPAIRS * F);
        l[h].br = doubles((size_t)LCOLS * F); l[h].bi = doubles((size_t)LCOLS * F);
    }
    for (int t = 0; t < frames; t++) {
        if (!usable[t] || w->gap[t + 1]) continue;
        int h = (t / 12) % 2, k = n[h]++;
        local_columns(w, t, r[h].ar + k * LCOLS, r[h].ai + k * LCOLS);
        r[h].yr[k] = w->yr + (size_t)(t + 1) * F; r[h].yi[k] = w->yi + (size_t)(t + 1) * F; r[h].w[k] = w->weight + (size_t)t * F;
    }
    float *heard_r = floats((size_t)(frames + 2) * F), *heard_i = floats((size_t)(frames + 2) * F);
    float *tr = floats((size_t)LCOLS * F), *ti = floats((size_t)LCOLS * F);
    double *error = doubles(F);
    if (n[0] >= 8 && n[1] >= 8) {
        for (int round = 0; round < 2; round++) {
            for (int h = 0; h < 2; h++) {
                memset(l[h].gr, 0, sizeof(double) * LPAIRS * F); memset(l[h].gi, 0, sizeof(double) * LPAIRS * F);
                memset(l[h].br, 0, sizeof(double) * LCOLS * F); memset(l[h].bi, 0, sizeof(double) * LCOLS * F);
                equations(LCOLS, n[h], r[h].ar, r[h].ai, r[h].yr, r[h].yi, r[h].w, l[h].gr, l[h].gi, l[h].br, l[h].bi);
            }
            double cost[VERDICTS][CHOICES + 2] = {{0}};
            for (int c = 0; c < CHOICES + 2; c++) {
                memset(error, 0, sizeof(double) * F);
                for (int h = 0; h < 2; h++) {
                    if (c < CHOICES) {
                        for (int f = 0; f < F; f++) {
                            float a[LCOLS], b[LCOLS];
                            solve_local(f, hold[c], &l[h], NULL, s, a, b);
                            for (int q = 0; q < LCOLS; q++) { tr[(size_t)q * F + f] = a[q]; ti[(size_t)q * F + f] = b[q]; }
                        }
                    } else {
                        memset(tr, 0, sizeof(float) * LCOLS * F); memset(ti, 0, sizeof(float) * LCOLS * F);
                        for (int f = 0; f < F; f++) tr[f] = 1;
                    }
                    local_error(&r[1 - h], n[1 - h], c == NONE ? NULL : tr, ti, error);
                }
                for (int f = 0; f < F; f++) cost[verdict[f]][c] += error[f] * (c == NONE ? 0.99 : 1);
            }
            int best[VERDICTS];
            for (int v = 0; v < VERDICTS; v++) {
                best[v] = 0;
                for (int c = 1; c < CHOICES + 2; c++) if (cost[v][c] < cost[v][best[v]]) best[v] = c;
            }
            for (int f = 0; f < F; f++) {
                float a[LCOLS] = {0}, b[LCOLS] = {0};
                int c = best[verdict[f]];
                if (c < CHOICES) solve_local(f, hold[c], &l[0], &l[1], s, a, b);
                else if (c == AS_IS) a[0] = 1;
                for (int q = 0; q < LCOLS; q++) { cr[(size_t)q * F + f] = a[q]; ci[(size_t)q * F + f] = b[q]; }
            }
            if (round == 1) break;
            for (int t = -1; t <= frames; t++) {
                const float *a[LCOLS], *b[LCOLS];
                local_columns(w, t, a, b);
                float *restrict hr = heard_r + (size_t)(t + 1) * F, *restrict hi = heard_i + (size_t)(t + 1) * F;
                for (int q = 0; q < LCOLS; q++) {
                    const float *restrict g = cr + (size_t)q * F, *restrict h = ci + (size_t)q * F, *restrict x = a[q], *restrict y = b[q];
                    for (int f = 0; f < F; f++) { hr[f] += x[f] * g[f] - y[f] * h[f]; hi[f] += x[f] * h[f] + y[f] * g[f]; }
                }
            }
            weigh(w, m, heard_r, heard_i);
        }
    }
    for (int h = 0; h < 2; h++) { rows_destroy(r[h]); free(l[h].gr); free(l[h].gi); free(l[h].br); free(l[h].bi); }
    free(heard_r); free(heard_i); free(tr); free(ti); free(error);
}

void pb_render(pb_work *w, const pb_model *m, const pb_sums *s, const unsigned char *usable, int adapts, int fade, int fades_in, int fades_out, float *out) {
    int n = w->frames;
    explain(w, m);
    float *cr = floats((size_t)LCOLS * F), *ci = floats((size_t)LCOLS * F);
    for (int f = 0; f < F; f++) cr[f] = 1;
    if (adapts) {
        weigh(w, m, w->er, w->ei);
        adapt(w, m, s, usable, cr, ci);
    }
    memset(out, 0, sizeof(float) * ((size_t)(n - 1) * PB_HOP + PB_FRAME));
    float *hr = floats(F), *hi = floats(F);
    for (int t = 0; t < n; t++) {
        const float *a[LCOLS], *b[LCOLS];
        local_columns(w, t, a, b);
        memset(hr, 0, sizeof(float) * F); memset(hi, 0, sizeof(float) * F);
        for (int q = 0; q < LCOLS; q++) {
            const float *restrict g = cr + (size_t)q * F, *restrict h = ci + (size_t)q * F, *restrict x = a[q], *restrict y = b[q];
            for (int f = 0; f < F; f++) { hr[f] += x[f] * g[f] - y[f] * h[f]; hi[f] += x[f] * h[f] + y[f] * g[f]; }
        }
        pb_fft_inverse(w->fft, hr, hi, w->frame, w->scratch);
        double at = sin(PI * (t + 0.5) / (2 * fade));
        int first = t < fade;
        // The squared window adds up to 2 over the frames that overlap.
        float gain = 0.5f * (float)((first ? fades_in : fades_out) ? at * at : 1);
        float *restrict o = out + (size_t)t * PB_HOP;
        for (int i = 0; i < PB_FRAME; i++) o[i] += w->frame[i] * w->window[i] * gain;
    }
    free(cr); free(ci); free(hr); free(hi);
}
