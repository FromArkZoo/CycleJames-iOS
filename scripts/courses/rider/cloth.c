// Position-based cloth (XPBD, small steps) for the rider's kit. Built and called by cloth.py.
//
// Threads are length constraints that give under pull and under push by different amounts; folds resist through the distance
// across each edge. The body is a cloud of skin points with normals: cloth is kept `gap` outside the nearest of them.
#include <math.h>
#include <stdlib.h>
#include <string.h>
typedef float F;
typedef struct { F x, y, z; } V;
static inline V sub(V a, V b) { return (V){a.x - b.x, a.y - b.y, a.z - b.z}; }
static inline V add(V a, V b) { return (V){a.x + b.x, a.y + b.y, a.z + b.z}; }
static inline V mul(V a, F k) { return (V){a.x * k, a.y * k, a.z * k}; }
static inline F dot(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }

typedef struct { V lo; F cell; int nx, ny, nz; int *start, *item; } Grid;
static Grid grid_make(const V *p, int n, F cell) {
    Grid g; V lo = p[0], hi = p[0];
    for (int i = 1; i < n; i++) {
        if (p[i].x < lo.x) lo.x = p[i].x; if (p[i].y < lo.y) lo.y = p[i].y; if (p[i].z < lo.z) lo.z = p[i].z;
        if (p[i].x > hi.x) hi.x = p[i].x; if (p[i].y > hi.y) hi.y = p[i].y; if (p[i].z > hi.z) hi.z = p[i].z;
    }
    g.lo = lo; g.cell = cell;
    g.nx = (int)((hi.x - lo.x) / cell) + 1; g.ny = (int)((hi.y - lo.y) / cell) + 1; g.nz = (int)((hi.z - lo.z) / cell) + 1;
    int m = g.nx * g.ny * g.nz; g.start = calloc(m + 1, sizeof(int)); g.item = malloc(n * sizeof(int));
    int *c = malloc(n * sizeof(int));
    for (int i = 0; i < n; i++) {
        c[i] = ((int)((p[i].z - lo.z) / cell) * g.ny + (int)((p[i].y - lo.y) / cell)) * g.nx + (int)((p[i].x - lo.x) / cell); g.start[c[i] + 1]++;
    }
    for (int i = 0; i < m; i++) g.start[i + 1] += g.start[i];
    int *at = malloc(m * sizeof(int)); memcpy(at, g.start, m * sizeof(int));
    for (int i = 0; i < n; i++) g.item[at[c[i]]++] = i;
    free(at); free(c); return g;
}
static void grid_free(Grid *g) { free(g->start); free(g->item); }
/// Nearest point whose normal agrees with `n` (cloth in the crease of a joint must not catch on the far side of it).
static int nearest(const Grid *g, const V *p, const V *pn, V q, const V *n, int reach) {
    int cx = (int)floorf((q.x - g->lo.x) / g->cell), cy = (int)floorf((q.y - g->lo.y) / g->cell), cz = (int)floorf((q.z - g->lo.z) / g->cell), best = -1;
    F bd = 1e9f;
    for (int r = 0; r <= reach; r++) {
        for (int z = cz - r; z <= cz + r; z++) for (int y = cy - r; y <= cy + r; y++) for (int x = cx - r; x <= cx + r; x++) {
            if (abs(z - cz) != r && abs(y - cy) != r && abs(x - cx) != r) continue;
            if (x < 0 || y < 0 || z < 0 || x >= g->nx || y >= g->ny || z >= g->nz) continue;
            int c = (z * g->ny + y) * g->nx + x;
            for (int k = g->start[c]; k < g->start[c + 1]; k++) {
                int i = g->item[k]; V d = sub(q, p[i]); F e = dot(d, d);
                if (e < bd && (!n || dot(*n, pn[i]) > 0)) { bd = e; best = i; }
            }
        }
        if (best >= 0 && bd < (r * g->cell) * (r * g->cell)) break;
    }
    return best;
}

/// Settles cloth on a body that holds still.
/// edges: a, b per thread, rest length, pull and push compliance (m/N-ish; 0 is stiff); bends likewise.
/// gap: per point, metres outside the skin; cling: per point, share of the way pulled to `gap` each step when it stands off.
void settle(int n, V *x, const int *tri, int nt, int ne, const int *e, const F *L, const F *pull, const F *push, int nb, const int *b, const F *BL, const F *bend,
            const V *body, const V *bodyN, int nbody, const F *gap, const F *cling, const F *pin, const V *home, V gravity, F dt, int steps, F damp, F grip) {
    V *v = calloc(n, sizeof(V)), *p = malloc(n * sizeof(V)), *nn = calloc(n, sizeof(V));
    int *near = malloc(n * sizeof(int));
    Grid g = grid_make(body, nbody, 0.012f);
    F k2 = 1 / (dt * dt);
    for (int s = 0; s < steps; s++) {
        if (s % 12 == 0) {
            memset(nn, 0, n * sizeof(V));
            for (int t = 0; t < nt; t++) {
                int i = tri[3 * t], j = tri[3 * t + 1], k = tri[3 * t + 2]; V a = sub(x[j], x[i]), c = sub(x[k], x[i]);
                V m = {a.y * c.z - a.z * c.y, a.z * c.x - a.x * c.z, a.x * c.y - a.y * c.x};
                nn[i] = add(nn[i], m); nn[j] = add(nn[j], m); nn[k] = add(nn[k], m);
            }
            for (int i = 0; i < n; i++) near[i] = nearest(&g, body, bodyN, x[i], &nn[i], 4);
        }
        for (int i = 0; i < n; i++) { v[i] = mul(add(v[i], mul(gravity, dt)), damp); p[i] = add(x[i], mul(v[i], dt)); }
        for (int c = 0; c < ne; c++) {
            int i = e[2 * c], j = e[2 * c + 1]; V d = sub(p[i], p[j]); F l = sqrtf(dot(d, d)); if (l < 1e-9f) continue;
            F C = l - L[c], a = (C > 0 ? pull[c] : push[c]) * k2, q = -C / (2 + a) / l;
            p[i] = add(p[i], mul(d, q)); p[j] = sub(p[j], mul(d, q));
        }
        for (int c = 0; c < nb; c++) {
            int i = b[2 * c], j = b[2 * c + 1]; V d = sub(p[i], p[j]); F l = sqrtf(dot(d, d)); if (l < 1e-9f) continue;
            F q = -(l - BL[c]) / (2 + bend[c] * k2) / l;
            p[i] = add(p[i], mul(d, q)); p[j] = sub(p[j], mul(d, q));
        }
        for (int i = 0; i < n; i++) {
            if (pin[i] > 0) p[i] = add(p[i], mul(sub(home[i], p[i]), pin[i]));
            int k = near[i]; if (k < 0) continue;
            F h = dot(sub(p[i], body[k]), bodyN[k]) - gap[i];
            if (h < 0) {
                p[i] = sub(p[i], mul(bodyN[k], h));
                // Skin and cloth grip each other.
                V m = sub(p[i], x[i]); m = sub(m, mul(bodyN[k], dot(m, bodyN[k]))); p[i] = sub(p[i], mul(m, grip));
            } else if (h < 0.03f) p[i] = sub(p[i], mul(bodyN[k], h * cling[i]));
        }
        for (int i = 0; i < n; i++) { v[i] = mul(sub(p[i], x[i]), 1 / dt); x[i] = p[i]; }
    }
    grid_free(&g); free(v); free(p); free(nn); free(near);
}

/// One frame of cloth on a body that moves from `b0` to `b1` while it lasts (dress.py).
/// aim, hold: where a point is drawn to and how firmly (0-1 each step, both already per point); clip: pairs closed this frame (a zip).
/// wind: the air's speed at each point; drag: how fast cloth takes up the air's speed across itself, 1/s. thick: cloth keeps this far from itself (0: does not mind).
void dress(int n, V *x, V *v, const int *tri, int nt, int ne, const int *e, const F *L, F pull, F push, int nb, const int *b, const F *BL, F bend, int nz, const int *z,
           const V *b0, const V *b1, const V *bodyN, int nbody, const F *gap, const V *aim0, const V *aim1, const F *hold, const V *wind, F drag, V gravity, F dt, int steps, F damp, F grip,
           const V *rest, F thick) {
    V *p = malloc(n * sizeof(V)), *nn = calloc(n, sizeof(V)); int *near = malloc(n * sizeof(int)), *pairs = 0, np = 0, room = 0;
    F k2 = 1 / (dt * dt); Grid g = grid_make(b1, nbody, 0.014f);
    for (int s = 0; s < steps; s++) {
        F f = (F)(s + 1) / steps;
        if (s % 5 == 0) {
            memset(nn, 0, n * sizeof(V));
            for (int t = 0; t < nt; t++) {
                int i = tri[3 * t], j = tri[3 * t + 1], k = tri[3 * t + 2]; V a = sub(x[j], x[i]), c = sub(x[k], x[i]);
                V m = {a.y * c.z - a.z * c.y, a.z * c.x - a.x * c.z, a.x * c.y - a.y * c.x};
                nn[i] = add(nn[i], m); nn[j] = add(nn[j], m); nn[k] = add(nn[k], m);
            }
            for (int i = 0; i < n; i++) { nn[i] = mul(nn[i], 1 / sqrtf(dot(nn[i], nn[i]) + 1e-20f)); near[i] = nearest(&g, b1, bodyN, x[i], 0, 4); }
        }
        if (thick > 0 && s % 5 == 0) {
            np = 0; F r = thick * 1.8f, far = 2.6f * thick; Grid c = grid_make(x, n, r);
            for (int i = 0; i < n; i++) {
                int cx = (int)((x[i].x - c.lo.x) / r), cy = (int)((x[i].y - c.lo.y) / r), cz = (int)((x[i].z - c.lo.z) / r);
                for (int zz = cz - 1; zz <= cz + 1; zz++) for (int y = cy - 1; y <= cy + 1; y++) for (int xx = cx - 1; xx <= cx + 1; xx++) {
                    if (xx < 0 || y < 0 || zz < 0 || xx >= c.nx || y >= c.ny || zz >= c.nz) continue;
                    int q = (zz * c.ny + y) * c.nx + xx;
                    for (int k = c.start[q]; k < c.start[q + 1]; k++) {
                        int j = c.item[k]; if (j <= i) continue; V d = sub(x[i], x[j]), h = sub(rest[i], rest[j]);
                        if (dot(d, d) > r * r || dot(h, h) < far * far) continue;
                        if (np == room) { room = room ? room * 2 : 65536; pairs = realloc(pairs, room * 2 * sizeof(int)); }
                        pairs[2 * np] = i; pairs[2 * np + 1] = j; np++;
                    }
                }
            }
            grid_free(&c);
        }
        for (int i = 0; i < n; i++) {
            V u = sub(wind[i], v[i]); v[i] = add(v[i], mul(gravity, dt)); F a = dot(u, nn[i]) * drag * dt; if (a > 0.3f) a = 0.3f; if (a < -0.3f) a = -0.3f; v[i] = mul(add(v[i], mul(nn[i], a)), damp);
            F q = sqrtf(dot(v[i], v[i])); if (q > 6) v[i] = mul(v[i], 6 / q); p[i] = add(x[i], mul(v[i], dt));
        }
        for (int c = 0; c < ne; c++) {
            int i = e[2 * c], j = e[2 * c + 1]; V d = sub(p[i], p[j]); F l = sqrtf(dot(d, d)); if (l < 1e-9f) continue;
            F C = l - L[c], a = (C > 0 ? pull : push) * k2, q = -C / (2 + a) / l; p[i] = add(p[i], mul(d, q)); p[j] = sub(p[j], mul(d, q));
        }
        for (int c = 0; c < nb; c++) {
            int i = b[2 * c], j = b[2 * c + 1]; V d = sub(p[i], p[j]); F l = sqrtf(dot(d, d)); if (l < 1e-9f) continue;
            F q = -(l - BL[c]) / (2 + bend * k2) / l; p[i] = add(p[i], mul(d, q)); p[j] = sub(p[j], mul(d, q));
        }
        for (int c = 0; c < np; c++) {
            int i = pairs[2 * c], j = pairs[2 * c + 1]; V d = sub(p[i], p[j]); F l = sqrtf(dot(d, d)); if (l < 1e-9f || l > thick) continue;
            F q = 0.25f * (thick - l) / l; p[i] = add(p[i], mul(d, q)); p[j] = sub(p[j], mul(d, q));
        }
        for (int i = 0; i < n; i++) {
            if (hold[i] > 0) { V a = add(mul(aim0[i], 1 - f), mul(aim1[i], f)); p[i] = add(p[i], mul(sub(a, p[i]), hold[i])); }
            int k = near[i]; if (k < 0) continue;
            V at = add(mul(b0[k], 1 - f), mul(b1[k], f)), d = sub(p[i], at); if (dot(d, d) > 0.05f * 0.05f) continue;
            F h = dot(d, bodyN[k]) - gap[i];
            if (h < 0) {
                if (h < -0.009f) h = -0.009f;                                // out of him gently
                p[i] = sub(p[i], mul(bodyN[k], h)); V w = mul(sub(b1[k], b0[k]), 1.0f / steps), m = sub(sub(p[i], x[i]), w); m = sub(m, mul(bodyN[k], dot(m, bodyN[k]))); p[i] = sub(p[i], mul(m, grip));
            }
        }
        for (int c = 0; c < nz; c++) { int i = z[2 * c], j = z[2 * c + 1]; V m = mul(add(p[i], p[j]), 0.5f); p[i] = p[j] = m; }
        for (int i = 0; i < n; i++) { v[i] = mul(sub(p[i], x[i]), 1 / dt); x[i] = p[i]; }
    }
    grid_free(&g); free(p); free(nn); free(near); free(pairs);
}

/// Index of the body point nearest each query (normals may be NULL).
void closest(const V *q, const V *qn, int n, const V *body, const V *bodyN, int nbody, F cell, int reach, int *out) {
    Grid g = grid_make(body, nbody, cell);
    for (int i = 0; i < n; i++) out[i] = nearest(&g, body, bodyN, q[i], qn ? &qn[i] : 0, reach);
    grid_free(&g);
}
