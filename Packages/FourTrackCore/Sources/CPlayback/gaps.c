#include "playback.h"
#include <math.h>
#include <string.h>

int pb_inspect(const float *mic, int count, int *run, double *power) {
    int missing = 0;
    double sum = 0;
    for (int i = 0; i < count; i++) {
        sum += (double)mic[i] * mic[i];
        *run = mic[i] == 0 ? *run + 1 : 0;
        if (*run == PB_GAP) missing += PB_GAP;
        else if (*run > PB_GAP) missing++;
    }
    *power += sum;
    return missing;
}

int pb_keep_gaps(const float *mic, int count, float *out) {
    int run = 0;
    for (int i = 0; i <= count + 2 * PB_GAP; i++) {
        if (i < count + 2 * PB_GAP && mic[i] == 0) {
            run++;
            continue;
        }
        if (run >= PB_GAP) {
            // In `out` it is mic[from] ..< mic[to].
            int from = i - run - PB_GAP, to = i - PB_GAP;
            from = from < 0 ? 0 : from;
            to = to > count ? count : to;
            if (to > from) memset(out + from, 0, sizeof(float) * (size_t)(to - from));
        }
        run = 0;
    }
    int whole = 1;
    for (int i = 0; i < count; i++) whole &= isfinite(out[i]) != 0;
    return whole;
}

float pb_loudest(const float *x, int count) {
    float most = 0;
    for (int i = 0; i < count; i++) {
        float here = fabsf(x[i]);
        if (here > most) most = here;
    }
    return most;
}
