import SceneKit
import simd

/// His jacket, and how he puts it on (scripts/courses/rider: jacket.py cuts
/// it, dress.py simulates the cloth, export_jacket.py packs it).
///
/// Three things are drawn, never all at once. While he dresses, the `shell`
/// and its `lining` hang from a couple of hundred anchors that play back the
/// simulated cloth in the frame of his chest; from `done` on, the `worn`
/// jacket sits on his own bones. The two are the same mesh, and at `done` the
/// same shape in the same place, so the change can't be seen.
final class RiderJacket {
    /// What his upper body does at a moment, to be mixed with riding on.
    struct Moment {
        /// How much of the right hand, the left hand and the trunk is his own (0: they ride).
        var own = SIMD3<Float>()
        /// Lean of the chest and pelvis from upright, the neck back from the chest, the look down and to the right; radians.
        var lean: Float = 0, tilt: Float = 0, nape: Float = 0, down: Float = 0, yaw: Float = 0
        /// Each hand and which way its elbow points, in the chest's frame; 1 is the grip on a hood.
        var hands = [matrix_identity_float4x4, matrix_identity_float4x4]
        var elbows = [SIMD3<Float>](repeating: SIMD3(0, -1, 0), count: 2)
        var grips: [Float] = [1, 1]
    }

    private struct Header: Decodable {
        struct Dressing: Decodable {
            let anchors, frames, moves, tracks, movesAt: Int
            let fps, first, done, end, zipped, movesFps: Float
            let centre: [Float]
        }
        let dressing: Dressing
        let parts: [RiderModel.PackedPart]
    }

    /// Seconds from the moment he lets go of the bars: the cloth is out of
    /// his pocket, the zip is shut, the jacket is worn, his hands are back.
    let first, zipped, done, end: Float
    private let parts: [String: RiderModel.Part]
    private let count, frames, moveCount: Int
    private let fps, movesFps: Float
    private let centres: [SIMD3<Float>]
    private let tracks: [Int16], moves: [Float]
    private var anchors: [SCNNode] = []
    private(set) var shell: SCNNode?, lining: SCNNode?, worn: SCNNode?

    init?() {
        guard let url = RiderModel.url("cj_rider_jacket", "bin"), let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let (h, base) = RiderModel.header(data, as: Header.self) else { return nil }
        let d = h.dressing, n = d.anchors * d.frames * 12, m = d.moves * 30
        guard d.anchors > 0, d.frames > 1, d.moves > 1, d.centre.count == d.anchors * 3,
              base + d.tracks + n * 2 <= data.count, base + d.movesAt + m * 4 <= data.count else { return nil }
        (first, zipped, done, end) = (d.first, d.zipped, d.done, d.end)
        (count, frames, moveCount, fps, movesFps) = (d.anchors, d.frames, d.moves, d.fps, d.movesFps)
        centres = (0..<d.anchors).map { SIMD3(d.centre[$0 * 3], d.centre[$0 * 3 + 1], d.centre[$0 * 3 + 2]) }
        var tracks = [Int16](repeating: 0, count: n), moves = [Float](repeating: 0, count: m), parts: [String: RiderModel.Part] = [:]
        data.withUnsafeBytes { raw in
            tracks.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[(base + d.tracks)..<(base + d.tracks + n * 2)])) }
            moves.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[(base + d.movesAt)..<(base + d.movesAt + m * 4)])) }
            for p in h.parts { parts[p.name] = RiderModel.part(p, raw, base) }
        }
        (self.tracks, self.moves, self.parts) = (tracks, moves, parts)
        guard parts["worn"] != nil, parts["shell"] != nil, parts["lining"] != nil else { return nil }
    }

    /// Builds what is drawn, all hidden: the worn jacket on `bones`, the rest on anchors that hang from the chest.
    func dress(_ root: SCNNode, model: RiderModel, bones: [SCNNode], outside: SCNMaterial, inside: SCNMaterial) {
        guard let w = parts["worn"], let s = parts["shell"], let l = parts["lining"] else { return }
        let chest = bones[RiderModel.Bone.chest.rawValue]
        anchors = centres.map { c in
            let a = SCNNode()
            a.simdTransform = RiderMath.translation(c)
            chest.addChildNode(a)
            return a
        }
        let unbind = centres.map { RiderMath.translation(-$0) }
        let worn = model.skinned(w, material: outside, bones: bones, root: root)
        let shell = RiderModel.skinned(s, material: outside, bones: anchors, unbind: unbind, root: root)
        let lining = RiderModel.skinned(l, material: inside, bones: anchors, unbind: unbind, root: root)
        (self.worn, self.shell, self.lining) = (worn, shell, lining)
        lining.castsShadow = false
        for n in [worn, shell, lining] {
            // The cloth swings well clear of where it is bound.
            n.boundingBox = (SCNVector3(-1.1, 0, -1.3), SCNVector3(1.1, 2.1, 1.3))
            n.isHidden = true
            root.addChildNode(n)
        }
    }

    /// Everything he does at `t`.
    func moment(at t: Float) -> Moment {
        let f = min(max(t * movesFps, 0), Float(moveCount - 1) - 1e-3), i = Int(f) * 30, k = f - f.rounded(.down)
        func v(_ c: Int) -> Float { moves[i + c] + (moves[i + 30 + c] - moves[i + c]) * k }
        func v3(_ c: Int) -> SIMD3<Float> { SIMD3(v(c), v(c + 1), v(c + 2)) }
        var m = Moment()
        m.own = v3(0)
        (m.lean, m.tilt, m.nape, m.down, m.yaw) = (v(3), v(4), v(5), v(6), v(7))
        for s in 0...1 {
            let c = 8 + s * 11
            func turn(_ o: Int) -> simd_quatf { simd_quatf(ix: moves[o + c + 3], iy: moves[o + c + 4], iz: moves[o + c + 5], r: moves[o + c + 6]) }
            var h = simd_float4x4(simd_slerp(turn(i), turn(i + 30), k))
            h.columns.3 = SIMD4(v3(c), 1)
            m.hands[s] = h
            m.elbows[s] = v3(c + 7)
            m.grips[s] = v(c + 10)
        }
        return m
    }

    /// Hangs the cloth as it is at `t` (between `first` and `done`).
    func hang(at t: Float) {
        guard !anchors.isEmpty else { return }
        let f = min(max((t - first) * fps, 0), Float(frames - 1) - 1e-3), i = Int(f), k = f - f.rounded(.down), n = count * 12
        let a = (1 - k) * 4 / 32767, b = k * 4 / 32767
        tracks.withUnsafeBufferPointer { p in
            for j in 0..<count {
                let o = i * n + j * 12
                func c(_ q: Int, _ w: Float) -> SIMD4<Float> {
                    SIMD4(Float(p[o + q]) * a + Float(p[o + n + q]) * b, Float(p[o + q + 1]) * a + Float(p[o + n + q + 1]) * b,
                          Float(p[o + q + 2]) * a + Float(p[o + n + q + 2]) * b, w)
                }
                anchors[j].simdTransform = simd_float4x4(columns: (c(0, 0), c(3, 0), c(6, 0), c(9, 1)))
            }
        }
    }
}
