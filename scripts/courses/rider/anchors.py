"""Boils the simulated jacket down for the app: anchors that move, and how much each point of the jacket follows its nearest few.

python anchors.py <build dir> [anchors] [frames a second]   reads dress.npz, jacket.npz; writes anchors.npz
Every anchor's movement is any straight-line map (it may stretch and shear), found together with the shares by least squares.
"""
import sys, time
from concurrent.futures import ThreadPoolExecutor
import numpy as np
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import dijkstra
import cloth
from dress import ready, inv, touching, DONE


def clear(q, B, A, gap=0.004, deep=0.030, rounds=2):
    """Cloth that has sunk into him, brought out to lie `gap` above him, its neighbours following. And how many millimetres each point was under."""
    from scipy.spatial import cKDTree
    p, n = B; tree = cKDTree(p); under = None
    for k in range(rounds):
        r, i = tree.query(q, k=5); w = 1 / (r + 2e-3); w /= w.sum(1, keepdims=True); c, m = (p[i] * w[..., None]).sum(1), (n[i] * w[..., None]).sum(1); m /= np.maximum(np.linalg.norm(m, axis=1, keepdims=True), 1e-9); v = q - c; h = (v * m).sum(1); near = (np.linalg.norm(v - h[:, None] * m, axis=1) < 0.012) & (h > -deep) & (h < gap)
        if k == 0: under = np.where(near & (h < 0), -h * 1000, 0)
        push = np.where(near, gap - h, 0)[:, None] * m; soft = push.copy()
        for _ in range(3): soft = np.where(near[:, None], push, 0.9 * (A @ soft))
        q = q + soft
    return q, under


def fit(X, N, T, rest, K=220, near=8, keep=4, rounds=4, h=0.012, mu=0.35, log=print):
    """X, N: frames x points x 3 (places and which way is out), the last frame being the shape the anchors are bound in."""
    F, n = X.shape[:2]; E = cloth.edges_of(T); l = np.linalg.norm(rest[E[:, 0]] - rest[E[:, 1]], axis=1); G = csr_matrix((np.r_[l, l], (np.r_[E[:, 0], E[:, 1]], np.r_[E[:, 1], E[:, 0]])), (n, n))
    c = [int(np.argmax(rest[:, 1]))]; D = [dijkstra(G, indices=c[0])]                                    # spread evenly over the cloth, as an ant walks
    for _ in range(K - 1): d = np.min(D, 0) if len(D) < 2 else np.minimum(best, D[-1]); best = d; k = int(np.argmax(np.where(np.isfinite(d), d, 0))); c.append(k); D.append(dijkstra(G, indices=k))
    D = np.stack(D, 1); ix = np.argsort(D, 1)[:, :near]; dn = np.take_along_axis(D, ix, 1); r = np.maximum(dn[:, keep:keep + 1], 1e-6); w = np.clip(1 - dn / r, 0, 1) ** 2 + 1e-9; w[:, keep:] = 0; w /= w.sum(1, keepdims=True)
    x0, n0 = X[-1].astype(float), N[-1].astype(float); C = x0[c]; Y = np.concatenate([X.transpose(1, 0, 2).reshape(n, -1), np.sqrt(mu) * h * N.transpose(1, 0, 2).reshape(n, -1)]).astype(float)
    def solve(w):
        r = np.repeat(np.arange(n), near); q = ix.ravel(); v = w.ravel(); lx = x0[r] - C[q]; rows = np.r_[np.repeat(r, 4), np.repeat(r + n, 3)]; cols = np.r_[(q[:, None] * 4 + np.arange(4)).ravel(), (q[:, None] * 4 + np.arange(3)).ravel()]
        vals = np.r_[(np.c_[lx, np.ones(len(r))] * v[:, None]).ravel(), (np.sqrt(mu) * h * n0[r] * v[:, None]).ravel()]; P = csr_matrix((vals, (rows, cols)), (2 * n, 4 * K)); A = (P.T @ P).toarray(); s = np.trace(A) / len(A)
        reg = np.tile([1e-4, 1e-4, 1e-4, 1e-7], K) * s * 1e-2; M = np.linalg.solve(A + np.diag(reg), P.T @ Y + reg[:, None] * np.tile(np.concatenate([np.eye(3), C[0:1] * 0]), (K, 1)).reshape(4 * K, 3) @ np.tile(np.eye(3), F)); return M.reshape(K, 4, F, 3)
    for k in range(rounds):
        M = solve(w); e = 0; W2 = np.zeros_like(w)
        if k == rounds - 1: break
        for a in range(0, n, 1500):                                   # each point's shares, given the anchors' movements
            b = slice(a, min(a + 1500, n)); m = ix[b]; lx = x0[b][:, None] - C[m]; B = np.einsum("pqa,pqafd->pqfd", np.concatenate([lx, np.ones(lx.shape[:2] + (1,))], 2), M[m]).reshape(len(m), near, -1); Bn = np.sqrt(mu) * h * np.einsum("pa,pqafd->pqfd", n0[b], M[m][:, :, :3]).reshape(len(m), near, -1)
            B = np.concatenate([B, Bn], 2)[:, :, ::2]; y = np.concatenate([Y[b], Y[n + a:n + min(a + 1500, n)]], 1)[:, ::2]; g = B - y[:, None]; Q = np.einsum("pqf,prf->pqr", g, g); Q += np.eye(near) * (np.trace(Q, axis1=1, axis2=2)[:, None, None] * 2e-4 + 1e-9)
            on = np.ones((len(m), near), bool)
            for _ in range(near):                                     # shares add up to one, none below nothing, no more than `keep`
                A = Q * on[:, :, None] * on[:, None] + np.eye(near) * (~on)[:, None]; v = np.linalg.solve(A, on.astype(float)[:, :, None])[:, :, 0] * on; v /= v.sum(1, keepdims=True); low = np.where(on, v, 9).argmin(1); p = np.arange(len(m)); drop = (v[p, low] < 0) | (on.sum(1) > keep)
                if not drop.any(): break
                on[p[drop], low[drop]] = False
            W2[b] = v
        w = W2
    r = np.repeat(np.arange(n), near); out = np.zeros((F, n, 3))
    for q in range(near): lx = np.concatenate([x0 - C[ix[:, q]], np.ones((n, 1))], 1); out += np.einsum("pa,pafd->fpd", lx * w[:, q:q + 1], M[ix[:, q]])
    o = np.argsort(-w, 1)[:, :keep]; return C, M, np.take_along_axis(ix, o, 1), np.take_along_axis(w, o, 1), out


if __name__ == "__main__":
    d = sys.argv[1]; K = int(sys.argv[2]) if len(sys.argv) > 2 else 220; fps = int(sys.argv[3]) if len(sys.argv) > 3 else 24; t0 = time.time()
    mv, j, _kit = ready(d); D = np.load(d + "/dress.npz"); ts, xs = D["t"][::-1], D["x"][::-1]; T, rest = j["T"], j["rest"]; t = np.arange(int(np.ceil(ts[0] * fps)), int(np.floor(DONE * fps + 1e-6)) + 1) / fps; t = t if DONE - t[-1] < 1e-4 else np.r_[t, DONE]; X, N = [], []; E = cloth.edges_of(T); A = csr_matrix((np.ones(2 * len(E)), (np.r_[E[:, 0], E[:, 1]], np.r_[E[:, 1], E[:, 0]])), (len(rest),) * 2); A = csr_matrix(A.multiply(1 / A.sum(1)))
    body, _ = touching(mv, _kit, np.load(d + "/skin.npz"))
    def him(a): C, _ = mv.trunk(a); p, n = body(a); return ((p[::2] - C[:3, 3]) @ C[:3, :3]).astype(np.float32), (n[::2] @ C[:3, :3]).astype(np.float32)      # (worked out each time: kept, they fill the memory)
    def lie(a):                                                       # in the frame of his chest
        k = np.clip(np.searchsorted(ts, a) - 1, 0, len(ts) - 2); f = (a - ts[k]) / (ts[k + 1] - ts[k]); x = xs[k] * (1 - f) + xs[k + 1] * f; C, _ = mv.trunk(a); q = (x - C[:3, 3]) @ C[:3, :3]; s = 3 if a > 4.5 else 9
        for _ in range(int(round(s * min((DONE - a) * 4, 1)))):         # irons out creases as narrow as a thread, and folds that have turned over
            for w in (0.5, -0.52): q = q + w * (A @ q - q)
        g = 0.004 * min((DONE - a) * 2, 1)
        if a > 4.4 and g > 0: q, _ = clear(q, him(a), A, g)
        return q.astype(np.float32), cloth.vnormals(q, T).astype(np.float32)
    pool = ThreadPoolExecutor(3); X, N = zip(*pool.map(lie, t))
    X, N = np.stack(X), np.stack(N); print("%d frames, %d points" % X.shape[:2]); op = t > 4.4; goal = X
    print("%.0f s" % (time.time() - t0)); late = np.nonzero(op & (DONE - t > 0.3))[0]
    for turn in range(2):
        c, M, ix, w, out = fit(X, N, T, rest, K, rounds=3 + turn); Q, U = zip(*pool.map(lambda k: clear(out[k], him(t[k]), A, 0.0035), late)); U = np.stack(U)
        print("sunk into him: %.0f points a frame by over 1 mm, %.1f by over 4, worst %.1f mm at %.2f s; %.0f s" % ((U > 1).sum(1).mean(), (U > 4).sum(1).mean(), U.max(), t[late[U.max(1).argmax()]], time.time() - t0))
        if turn == 0:                                                 # what the anchors let sink is asked for a little further out, and they are fitted again
            X = X.copy()
            for k, q in zip(late, Q): X[k] += 1.5 * (q - out[k])
    e = np.linalg.norm(out - goal, axis=2) * 1000
    print("off by, mm: once open median %.1f, 95 %% %.1f, worst %.0f; as a roll median %.1f, 95 %% %.1f; last frame %.4f; %.0f s" % (np.median(e[op]), np.percentile(e[op], 95), e[op].max(), np.median(e[~op]), np.percentile(e[~op], 95), e[-1].max(), time.time() - t0))
    np.savez(d + "/anchors.npz", t=t, centre=c, move=M.astype(np.float32), index=ix, share=w, x=goal[-1], n=N[-1]); D = d
