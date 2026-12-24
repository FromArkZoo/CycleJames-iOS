// EAC, the 11-bit one- and two-channel pictures every Apple GPU reads: 4 bits a channel and point, far truer than ASTC to two
// numbers that have nothing to do with each other (a normal's x and z). Compiled and called by stelvio_range.py.
#include <stdint.h>
#include <stdlib.h>

static const int T[16][8] = {
    {-3, -6, -9, -15, 2, 5, 8, 14}, {-3, -7, -10, -13, 2, 6, 9, 12}, {-2, -5, -8, -13, 1, 4, 7, 12}, {-2, -4, -6, -13, 1, 3, 5, 12},
    {-3, -6, -8, -12, 2, 5, 7, 11}, {-3, -7, -9, -11, 2, 6, 8, 10}, {-4, -7, -8, -11, 3, 6, 7, 10}, {-3, -5, -8, -11, 2, 4, 7, 10},
    {-2, -6, -8, -10, 1, 5, 7, 9}, {-2, -5, -8, -10, 1, 4, 7, 9}, {-2, -4, -8, -10, 1, 3, 7, 9}, {-2, -5, -7, -10, 1, 4, 6, 9},
    {-3, -4, -7, -10, 2, 3, 6, 9}, {-1, -2, -3, -10, 0, 1, 2, 9}, {-4, -6, -8, -9, 3, 5, 7, 8}, {-3, -5, -7, -9, 2, 4, 6, 8}};

// One 4 x 4 block of values 0-2047, in columns, to its 8 bytes.
static void block(const int v[16], uint8_t *out) {
    int lo = v[0], hi = v[0];
    for (int k = 1; k < 16; k++) { if (v[k] < lo) lo = v[k]; if (v[k] > hi) hi = v[k]; }
    long best = -1;
    int bb = 0, bm = 0, bt = 0, bi[16] = {0};
    for (int t = 0; t < 16 && best != 0; t++) {
        int span = T[t][7] - T[t][3];
        int m0 = (hi - lo + span * 4) / (span * 8);
        for (int m = m0 - 1; m <= m0 + 1; m++) {
            if (m < 0 || m > 15) continue;
            int unit = m ? m * 8 : 1;
            // The base that sets the table's middle on the block's.
            int mid = (hi + lo) / 2 - (T[t][7] + T[t][3]) * unit / 2;
            int b0 = (mid - 4 + 4) / 8;
            for (int b = b0 - 1; b <= b0 + 1; b++) {
                if (b < 0 || b > 255) continue;
                long e = 0;
                int idx[16];
                for (int k = 0; k < 16; k++) {
                    long near = -1;
                    for (int q = 0; q < 8; q++) {
                        int x = b * 8 + 4 + T[t][q] * unit;
                        x = x < 0 ? 0 : x > 2047 ? 2047 : x;
                        long d = (long)(x - v[k]) * (x - v[k]);
                        if (near < 0 || d < near) { near = d; idx[k] = q; }
                    }
                    e += near;
                    if (best >= 0 && e >= best) break;
                }
                if (best < 0 || e < best) { best = e; bb = b; bm = m; bt = t; for (int k = 0; k < 16; k++) bi[k] = idx[k]; }
            }
        }
    }
    uint64_t w = (uint64_t)bb << 56 | (uint64_t)(bm << 4 | bt) << 48;
    for (int k = 0; k < 16; k++) w |= (uint64_t)bi[k] << (45 - 3 * k);
    for (int k = 0; k < 8; k++) out[k] = (uint8_t)(w >> (56 - 8 * k));
}

// `a`: h x w x 2 values 0-2047; `out`: 16 bytes a block, rows of blocks. Sides that are no multiple of four are held over.
void eac_rg(const uint16_t *a, int w, int h, uint8_t *out) {
    for (int y = 0; y < h; y += 4)
        for (int x = 0; x < w; x += 4)
            for (int c = 0; c < 2; c++, out += 8) {
                int v[16];
                for (int k = 0; k < 16; k++) {
                    int xx = x + k / 4, yy = y + k % 4;
                    v[k] = a[((yy < h ? yy : h - 1) * w + (xx < w ? xx : w - 1)) * 2 + c];
                }
                block(v, out);
            }
}
