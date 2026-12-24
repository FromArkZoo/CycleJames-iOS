// Texture baking for the rider: which triangle covers each texel, and how much open sky each point of him sees.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <dispatch/dispatch.h>
typedef struct { float x, y, z; } V;
static inline V sub(V a, V b) { return (V){a.x - b.x, a.y - b.y, a.z - b.z}; }
static inline V cross(V a, V b) { return (V){a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; }
static inline float dot(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }

/// uv: 3 corners a triangle, 0-1, v up; the picture's first row is v = 1. tri: -1 where nothing lies.
void raster(const float *uv, int nT, int S, int *tri, float *bary) {
    for (int i = 0; i < S * S; i++) tri[i] = -1;
    for (int t = 0; t < nT; t++) {
        const float *p = uv + t * 6; double x[3], y[3];
        for (int k = 0; k < 3; k++) x[k] = p[k * 2] * S - 0.5, y[k] = (1 - p[k * 2 + 1]) * S - 0.5;
        double d = (x[1] - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (y[1] - y[0]); if (fabs(d) < 1e-12) continue;
        int x0 = fmax(0, floor(fmin(x[0], fmin(x[1], x[2])))), x1 = fmin(S - 1, ceil(fmax(x[0], fmax(x[1], x[2]))));
        int y0 = fmax(0, floor(fmin(y[0], fmin(y[1], y[2])))), y1 = fmin(S - 1, ceil(fmax(y[0], fmax(y[1], y[2]))));
        for (int j = y0; j <= y1; j++) for (int i = x0; i <= x1; i++) {
            double b = ((i - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (j - y[0])) / d, c = ((x[1] - x[0]) * (j - y[0]) - (i - x[0]) * (y[1] - y[0])) / d;
            if (b < -1e-6 || c < -1e-6 || b + c > 1 + 1e-6) continue;
            int o = j * S + i; tri[o] = t; bary[o * 2] = b; bary[o * 2 + 1] = c;
        }
    }
}

// Rays against a box tree over the triangles.
typedef struct { V lo, hi; int a, n; } Box;            // n > 0: triangles a..a+n; else children a, a+1
typedef struct { Box *b; int nb; int *ix; const V *v; const int *T; V *mid; } Tree;
static float axis(V v, int k) { return k == 0 ? v.x : k == 1 ? v.y : v.z; }
static void bound(Tree *t, Box *b) {
    b->lo = (V){1e9, 1e9, 1e9}; b->hi = (V){-1e9, -1e9, -1e9};
    for (int i = b->a; i < b->a + b->n; i++) for (int k = 0; k < 3; k++) {
        V p = t->v[t->T[t->ix[i] * 3 + k]];
        b->lo = (V){fminf(b->lo.x, p.x), fminf(b->lo.y, p.y), fminf(b->lo.z, p.z)}; b->hi = (V){fmaxf(b->hi.x, p.x), fmaxf(b->hi.y, p.y), fmaxf(b->hi.z, p.z)};
    }
}
static void split(Tree *t, int i) {
    Box *b = t->b + i; bound(t, b); if (b->n <= 4) return;
    V s = sub(b->hi, b->lo); int k = s.x > s.y ? (s.x > s.z ? 0 : 2) : (s.y > s.z ? 1 : 2);
    float m = (axis(b->lo, k) + axis(b->hi, k)) / 2; int l = b->a, r = b->a + b->n - 1;
    while (l <= r) { if (axis(t->mid[t->ix[l]], k) < m) l++; else { int q = t->ix[l]; t->ix[l] = t->ix[r]; t->ix[r--] = q; } }
    int n = l - b->a; if (n == 0 || n == b->n) n = b->n / 2;
    int c = t->nb; t->nb += 2; int a = b->a, N = b->n;
    t->b[c] = (Box){.a = a, .n = n}; t->b[c + 1] = (Box){.a = a + n, .n = N - n}; b->a = c; b->n = 0;
    split(t, c); split(t, c + 1);
}
static float hit(const Tree *t, V o, V d, float far) {   // distance to the first thing hit, or far
    V inv = {1 / (fabsf(d.x) < 1e-9f ? 1e-9f : d.x), 1 / (fabsf(d.y) < 1e-9f ? 1e-9f : d.y), 1 / (fabsf(d.z) < 1e-9f ? 1e-9f : d.z)}; int st[64], n = 0; st[n++] = 0; float best = far;
    while (n) {
        const Box *b = t->b + st[--n];
        float x0 = (b->lo.x - o.x) * inv.x, x1 = (b->hi.x - o.x) * inv.x, y0 = (b->lo.y - o.y) * inv.y, y1 = (b->hi.y - o.y) * inv.y, z0 = (b->lo.z - o.z) * inv.z, z1 = (b->hi.z - o.z) * inv.z;
        float a = fmaxf(fmaxf(fminf(x0, x1), fminf(y0, y1)), fmaxf(fminf(z0, z1), 0)), c = fminf(fminf(fmaxf(x0, x1), fmaxf(y0, y1)), fminf(fmaxf(z0, z1), best));
        if (a > c) continue;
        if (!b->n) { st[n++] = b->a; st[n++] = b->a + 1; continue; }
        for (int i = b->a; i < b->a + b->n; i++) {
            const int *T = t->T + t->ix[i] * 3; V p = t->v[T[0]], e1 = sub(t->v[T[1]], p), e2 = sub(t->v[T[2]], p), h = cross(d, e2); float D = dot(e1, h); if (fabsf(D) < 1e-14f) continue;
            V s = sub(o, p); float u = dot(s, h) / D; if (u < 0 || u > 1) continue;
            V q = cross(s, e1); float w = dot(d, q) / D; if (w < 0 || u + w > 1) continue;
            float r = dot(e2, q) / D; if (r > 1e-5f && r < best) best = r;
        }
    }
    return best;
}
/// out: the cosine-weighted share of the sky each point sees; what is `far` away or more hides nothing, nearer things hide more.
void sky(const V *v, int nV, const int *T, int nT, const V *p, const V *n, int m, int rays, float lift, float far, float *out) {
    Tree t = {.b = malloc(sizeof(Box) * (2 * nT + 2)), .nb = 1, .ix = malloc(4 * nT), .v = v, .T = T, .mid = malloc(sizeof(V) * nT)};
    for (int i = 0; i < nT; i++) { V a = v[T[i * 3]], b = v[T[i * 3 + 1]], c = v[T[i * 3 + 2]]; t.ix[i] = i; t.mid[i] = (V){(a.x + b.x + c.x) / 3, (a.y + b.y + c.y) / 3, (a.z + b.z + c.z) / 3}; }
    t.b[0] = (Box){.a = 0, .n = nT}; split(&t, 0); const Tree *tp = &t;
    dispatch_apply((m + 255) / 256, DISPATCH_APPLY_AUTO, ^(size_t blk) {
        for (int i = (int)blk * 256; i < m && i < ((int)blk + 1) * 256; i++) {
            V N = n[i], a = fabsf(N.x) < 0.7f ? (V){1, 0, 0} : (V){0, 1, 0}, X = cross(a, N); float l = 1 / sqrtf(dot(X, X)); X = (V){X.x * l, X.y * l, X.z * l}; V Y = cross(N, X);
            V o = {p[i].x + N.x * lift, p[i].y + N.y * lift, p[i].z + N.z * lift}; float sum = 0; float turn = fmodf(i * 0.61803399f, 1);
            for (int k = 0; k < rays; k++) {
                float u = (k + 0.5f) / rays, r = sqrtf(u), f = 6.2831853f * fmodf(k * 0.61803399f + turn, 1), z = sqrtf(1 - u), x = r * cosf(f), y = r * sinf(f);
                V d = {X.x * x + Y.x * y + N.x * z, X.y * x + Y.y * y + N.y * z, X.z * x + Y.z * y + N.z * z};
                float h = hit(tp, o, d, far) / far; sum += h * sqrtf(h);
            }
            out[i] = sum / rays;
        }
    });
    free(t.b); free(t.ix); free(t.mid);
}
