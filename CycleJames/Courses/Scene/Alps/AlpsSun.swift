import Metal
import SceneKit
import simd

/// Something that stands in the sun's way: a mesh as `AlpsSunMap` draws it.
struct AlpsCaster: @unchecked Sendable {
    enum Kind: UInt32 {
        /// Land, road, walls, houses, boulders.
        case solid = 0
        /// Whole trees near by (which cast nothing themselves: see `draw`) and in the middle distance, cut out by their leaves.
        case near, mid
        /// The trees' pictures, turned to face the sun.
        case picture
        /// Grass and flowers.
        case tuft
    }

    let kind: Kind
    let vertices, indices: MTLBuffer
    let count: Int, wide: Bool, stride: Int
    /// The mesh's middle, from its own origin, and how far it reaches from there.
    let middle: SIMD3<Float>, radius: Float
    var origin = SIMD3<Float>.zero
}

/// The seconds that changes in the world are timed by.
enum AlpsClock {
    #if DEBUG
    /// Development (`AlpsDebugShots`, -alpsWalk): counted by frames, however long each takes to draw and save.
    nonisolated(unsafe) static var frames: Int?
    #endif
    static var now: Double {
        #if DEBUG
        if let frames { return Double(frames) / 60 }
        #endif
        return CACurrentMediaTime()
    }
}

/// A part of the world with what it casts.
final class AlpsNode: SCNNode {
    var casters: [AlpsCaster] = []
    /// Its material's twin that lets only some of the picture's points through, for while it comes or goes.
    var fader: SCNMaterial?
    private var whole: SCNMaterial?

    /// Draws the points of the picture whose place in the pattern lies between `a` and `b` (0-1); all of them, and it has its
    /// own material back. Two parts that share the pattern between them change over without a gap or a double.
    func show(_ a: Float, _ b: Float, _ materials: AlpsMaterials) {
        for c in childNodes { (c as? AlpsNode)?.show(a, b, materials) }
        guard let fader, let g = geometry else { return }
        if a <= 0, b >= 1 {
            guard let w = whole else { return }
            g.firstMaterial = w; whole = nil
            materials.gone(fader)
        } else {
            if whole == nil { whole = g.firstMaterial; materials.shown(fader); g.firstMaterial = fader }
            fader.setValue(NSNumber(value: a), forKey: "fadeFrom")
            fader.setValue(NSNumber(value: b), forKey: "fadeTo")
        }
    }

    /// Every material in it with maps to be told of.
    func each(_ f: (SCNMaterial) -> Void) {
        for c in childNodes { (c as? AlpsNode)?.each(f) }
        if let w = whole { f(w); if let fader { f(fader) } } else if let m = geometry?.firstMaterial { f(m) }
    }

    /// Its own casters and its children's, where they stand (parts are only ever moved, never turned).
    var allCasters: [AlpsCaster] {
        var out = casters
        for k in out.indices { out[k].origin = simdPosition }
        for c in childNodes { for var q in (c as? AlpsNode)?.allCasters ?? [] { q.origin += simdPosition; out.append(q) } }
        return out
    }
}

/// The sun's shadows of everything that stands still: five square maps round the rider, from 4 cm a texel to 4 m, each seen
/// from the sun and holding the height, along the sunlight, of whatever is struck first.
///
/// SceneKit's shadow map has to be drawn every frame and follows the camera, so it can only be small, and shadows ran in and
/// out over its edges. The sun here never moves and neither does the world, so these maps are drawn now and then instead, one
/// at a time, off the frame. A map's texels lie on one grid fixed to the ground: a new map draws every edge where the
/// old one had it. Each fades into the next by the distance from the eye alone, so that looking round changes nothing. All a
/// frame pays is the look-up. SceneKit's own map is left the one thing that moves, the rider (`AlpsLight`).
///
/// The maps live in one picture of six places. A new one goes into the free place and is swapped in once it is finished; the
/// place it frees is left alone until no frame that reads it can still be on its way. The new map does not take over at once:
/// what it shows may have changed (land in finer detail, a tree's own leaves in place of its picture), and shadows that
/// jump catch the eye. The two are mixed for a moment (`Turn`).
final class AlpsSunMap: @unchecked Sendable {
    /// Half the width of each map, and half the height it can tell apart, metres. `AlpsShaders.sunLib` has the same.
    static let halves: [Float] = [40, 120, 400, 1400, 4500]
    static let depths: [Float] = [120, 300, 900, 2500, 5000]
    /// A map serves up to `fades.to` of its half from the eye, and gives way to the next from `fades.from`.
    static let fades: (from: Float, to: Float) = (0.60, 0.78)
    static let columns = 3, rows = 2

    let texture: MTLTexture
    /// Texels a side of one map.
    let size: Int
    private let work: MTLTexture
    private let device: MTLDevice, queue: MTLCommandQueue
    private let solid, leaf: MTLRenderPipelineState
    private let leaves, far: MTLTexture
    private let encoding = DispatchQueue(label: "alps.sun", qos: .userInitiated)
    private let handOver: (near: Float, mid: Float, grass: Float)

    /// Per map: its middle along the sun's right, up and towards it, and the place it lies in (-1: none yet). Render thread.
    private(set) var levels = [SIMD4<Float>](repeating: SIMD4(0, 0, 0, -1), count: 5)
    private var resting: [(place: Int, frames: Int)] = []
    /// Maps that show something no longer so: where it is seen now, and where it may be later on.
    private var stale: Set<Int> = [], faint: Set<Int> = []
    private var quiet = 0
    /// When each map was last begun.
    private var begun = [Double](repeating: -1e9, count: 5)
    /// Seconds a map that shows something no longer so may go without being drawn again. (Without this the near ones, which
    /// follow the rider, always came first, and hillsides kept the shadows of land long since changed.)
    private static let staleS = [0.5, 1, 2.5, 5, 10]
    private var eye = SIMD3<Float>.zero

    /// The map that is giving way: whose, where it lay, and how far its successor has come in, 0-1.
    ///
    /// How far is told to the shaders by one texel, the first of the picture, which no map uses: there are a hundred materials
    /// and more, too many to be told every frame. It runs up in one turn and down in the next, so that the texel already
    /// holds the start of a turn when the materials hear of it, whichever the GPU sees first.
    private struct Turn { let level: Int, old: SIMD4<Float>, down: Bool; var share: Float = 0 }
    private var turn: Turn?, turning = false
    private var lastTime = 0.0, texelAt = 0
    private let texels: MTLBuffer
    /// Seconds a turn takes, by map: the near ones are drawn anew more often.
    private static let turnS: [Float] = [0.22, 0.38, 0.6, 0.7, 0.7]
    private static let texelCount = 64, texelStep = 256

    private let lock = NSLock()
    private var underway: (level: Int, at: SIMD4<Float>)?
    private var finished = false
    /// A map that could not be drawn (iOS stops a covered app's GPU work): it is tried again.
    private var lost: Int?
    /// Drawn so far (development).
    private(set) var drawn = 0

    init?(device: MTLDevice, size: Int, leaves: MTLTexture, far: MTLTexture, handOver: (near: Float, mid: Float, grass: Float)) {
        guard let library = Self.library, let queue = device.makeCommandQueue() else { return nil }
        func target(_ w: Int, _ h: Int, _ usage: MTLTextureUsage) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm, width: w, height: h, mipmapped: false)
            d.usage = usage; d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        func pipeline(_ fragment: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "al_sun_vertex")
            d.fragmentFunction = library.makeFunction(name: fragment)
            let c = d.colorAttachments[0]!
            c.pixelFormat = .r16Unorm
            // The highest along the sunlight wins: no depth buffer needed.
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .max; c.alphaBlendOperation = .max
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .one
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let texture = target(size * Self.columns, size * Self.rows, .shaderRead), let work = target(size, size, .renderTarget),
              let solid = pipeline("al_sun_solid"), let leaf = pipeline("al_sun_leaf"),
              let texels = device.makeBuffer(length: Self.texelCount * Self.texelStep, options: .storageModeShared) else { return nil }
        self.texels = texels
        self.device = device; self.queue = queue; self.size = size; self.texture = texture; self.work = work
        self.solid = solid; self.leaf = leaf; self.leaves = leaves; self.far = far; self.handOver = handOver
    }

    /// Where a map for an eye here lies: on whole texels, so that its grid never shifts against the ground.
    static func middle(_ eye: SIMD3<Float>, level: Int, size: Int) -> SIMD3<Float> {
        let tx = 2 * halves[level] / Float(size)
        func snap(_ v: Float) -> Float { (v / tx).rounded() * tx }
        return SIMD3(snap(simd_dot(eye, AlpsWeather.sunRight)), snap(simd_dot(eye, AlpsWeather.sunUp)), simd_dot(eye, AlpsWeather.toSun).rounded())
    }

    /// How much of its slack a map has used up: at 1 its edge would be seen.
    private func strain(_ k: Int, _ eye: SIMD3<Float>) -> Float {
        guard levels[k].w >= 0 else { return .greatestFiniteMagnitude }
        let a = Self.middle(eye, level: k, size: size), d = simd_abs(SIMD2(a.x - levels[k].x, a.y - levels[k].y))
        return max(max(d.x, d.y) / (Self.halves[k] * (1 - Self.fades.to) - 0.6), abs(a.z - levels[k].z) / (Self.depths[k] * 0.3))
    }

    /// New things have been hung in the world, or old ones taken away: the maps they show in are drawn again.
    func changed(_ casters: [AlpsCaster], eye: SIMD3<Float>) {
        let er = simd_dot(eye, AlpsWeather.sunRight), eu = simd_dot(eye, AlpsWeather.sunUp)
        for c in casters {
            let m = c.origin + c.middle, d = max(abs(simd_dot(m, AlpsWeather.sunRight) - er), abs(simd_dot(m, AlpsWeather.sunUp) - eu))
            for k in 0..<5 where Self.takes(c.kind, k) && d - c.radius < Self.halves[k] * Self.fades.to {
                if k == 0 || d + c.radius > Self.halves[k - 1] * Self.fades.from { stale.insert(k) } else { faint.insert(k) }
            }
        }
    }

    /// Which things a map draws. Pictures stand in for the trees beyond the middle distance.
    private static func takes(_ kind: AlpsCaster.Kind, _ level: Int) -> Bool {
        switch kind {
        case .solid: true
        case .near: false
        case .tuft: level == 0
        case .mid: level < 2
        case .picture: level == 1 || level == 2 || level == 3
        }
    }

    /// Once a frame, on the render thread. True when the maps in use have changed: `levels` must go to the materials.
    func update(eye: SIMD3<Float>, casters: () -> [AlpsCaster]) -> Bool {
        self.eye = eye
        for q in resting.indices { resting[q].frames -= 1 }
        quiet += 1
        let strains = (0..<5).map { ($0, strain($0, eye)) }, worst = strains.max { $0.1 < $1.1 }!
        let now = AlpsClock.now, dt = Float(min(max(now - lastTime, 0), 0.1))
        lastTime = now
        if turning, var t = turn {
            // (Faster when the next map is overdue.)
            t.share = min(t.share + dt / Self.turnS[t.level] * (worst.1 > 0.85 ? 3 : 1), 1)
            turn = t
            if t.share >= 1 { turning = false; resting.append((Int(t.old.w), 4)) }
        }
        tell()
        var swapped = AlpsShaders.eyeApart
        lock.lock()
        if finished, let u = underway {
            turn = Turn(level: u.level, old: levels[u.level], down: !(turn?.down ?? true))
            turning = true
            levels[u.level] = u.at
            underway = nil; finished = false
            log("takes over", u.level, u.at)
            swapped = true
        }
        let busy = underway != nil
        if let k = lost { stale.insert(k); lost = nil }
        lock.unlock()
        guard !busy, !turning else { return swapped }
        var next: Int?
        // (A far map takes its turn right after a near one's, when that has the most slack.)
        if worst.1 <= 0.5, let s = stale.filter({ now - begun[$0] > Self.staleS[$0] }).max(by: { now - begun[$0] - Self.staleS[$0] < now - begun[$1] - Self.staleS[$1] }) {
            next = s
        } else if worst.1 > 0.5 { next = worst.0 } else if quiet > 20, let s = stale.min() { next = s } else if quiet > 300 { next = faint.min() }
        guard let next, let place = free() else { return swapped }
        quiet = 0
        start(next, eye: eye, place: place, casters: casters())
        return swapped
    }

    #if DEBUG
    private let logs = ProcessInfo.processInfo.arguments.contains("-alpsSunLog")
    #endif
    private func log(_ what: String, _ k: Int, _ at: SIMD4<Float>, _ more: String = "") {
        #if DEBUG
        if logs { print(String(format: "alps sun %.2f: map %d %@, place %d, %.0f %.0f", AlpsClock.now, k, what, Int(at.w), at.x, at.y), more) }
        #endif
    }

    /// Writes how far the turn has come. Every frame, also between turns: one that iOS drops is made good by the next.
    private func tell() {
        let t = turn?.share ?? 1, e = t * t * (3 - 2 * t), v = turn?.down ?? true ? 1 - e : e
        texelAt = (texelAt + 1) % Self.texelCount
        texels.contents().storeBytes(of: UInt16((v * 65535).rounded()), toByteOffset: texelAt * Self.texelStep, as: UInt16.self)
        guard let b = queue.makeCommandBuffer(), let blit = b.makeBlitCommandEncoder() else { return }
        blit.copy(from: texels, sourceOffset: texelAt * Self.texelStep, sourceBytesPerRow: Self.texelStep, sourceBytesPerImage: Self.texelStep, sourceSize: MTLSize(width: 1, height: 1, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        b.commit()
    }

    /// All of them at once, waiting for them: before the world is shown, and after a jump.
    func fill(eye: SIMD3<Float>, casters: [AlpsCaster]) {
        self.eye = eye
        encoding.sync {}
        lock.lock(); underway = nil; finished = false; lock.unlock()
        resting = []
        if turning { turning = false; turn?.share = 1 }
        tell()
        for k in 0..<5 {
            let m = Self.middle(eye, level: k, size: size)
            levels[k] = SIMD4(m, Float(k))
            draw(k, at: levels[k], eye: eye, casters: casters)?.waitUntilCompleted()
        }
        stale = []; faint = []
    }

    private func free() -> Int? {
        // (`turning` keeps the sixth place: nothing is drawn meanwhile.)
        let used = Set(levels.map { Int($0.w) } + resting.filter { $0.frames > 0 }.map(\.place))
        resting.removeAll { $0.frames <= 0 }
        return (0..<Self.columns * Self.rows).first { !used.contains($0) }
    }

    private func start(_ k: Int, eye: SIMD3<Float>, place: Int, casters: [AlpsCaster]) {
        let at = SIMD4(Self.middle(eye, level: k, size: size), Float(place))
        log("starts", k, at, "strain \(strain(k, eye)) stale \(stale.sorted()) faint \(faint.sorted()); " + (1..<5).map { n in "\(casters.filter { $0.kind.rawValue == UInt32(n) }.count)" }.joined(separator: "/"))
        stale.remove(k); faint.remove(k)
        begun[k] = AlpsClock.now
        lock.lock(); underway = (k, at); finished = false; lock.unlock()
        encoding.async { [weak self] in
            guard let self else { return }
            let sent = draw(k, at: at, eye: eye, casters: casters) { [weak self] ok in
                guard let self else { return }
                lock.lock()
                // (After a jump `fill` has taken over, and this one is dropped.)
                if underway?.at == at { if ok { finished = true } else { underway = nil; lost = k } }
                lock.unlock()
            }
            if sent == nil { lock.lock(); underway = nil; lost = k; lock.unlock() }
        }
    }

    private struct Numbers {
        var right, up, sun: SIMD4<Float>        // the sun's axes; w: the map's middle along them
        var origin: SIMD4<Float>                // w: 1 / half the map's width
        var cut: SIMD4<Float>                   // the eye's x and z, and the distances its trees are drawn between
        var other: SIMD4<Float>                 // floats a vertex, kind, 1 / half its height
    }

    @discardableResult
    private func draw(_ k: Int, at: SIMD4<Float>, eye: SIMD3<Float>, casters: [AlpsCaster], done: (@Sendable (Bool) -> Void)? = nil) -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = work
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let b = queue.makeCommandBuffer(), let e = b.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let half = Self.halves[k], r = AlpsWeather.sunRight, u = AlpsWeather.sunUp, s = AlpsWeather.toSun
        var n = Numbers(right: SIMD4(r, at.x), up: SIMD4(u, at.y), sun: SIMD4(s, at.z), origin: .zero, cut: .zero, other: .zero)
        e.setCullMode(.none)
        var state: AlpsCaster.Kind?
        for c in casters where Self.takes(c.kind, k) {
            let m = c.origin + c.middle
            guard max(abs(simd_dot(m, r) - at.x), abs(simd_dot(m, u) - at.y)) < half + c.radius else { continue }
            if state != c.kind {
                state = c.kind
                e.setRenderPipelineState(c.kind == .solid ? solid : leaf)
                if c.kind != .solid { e.setFragmentTexture(c.kind == .picture ? far : leaves, index: 0) }
                n.cut = SIMD4(eye.x, eye.z, 0, 1e9)
                // The same trees, each once: their plainer meshes as far out as those are built (`AlpsStreamer.pick`), which is
                // past what the second map serves, and their pictures beyond. Never the finest ones: a tree's shadow would
                // change its shape on the road as the rider came up to it.
                switch c.kind {
                case .mid: n.cut.w = handOver.mid + 17
                case .picture: n.cut.z = k == 1 ? handOver.mid + 17 : 0
                case .tuft: n.cut.w = handOver.grass
                default: break
                }
            }
            n.origin = SIMD4(c.origin, 1 / half)
            n.other = SIMD4(Float(c.stride), Float(c.kind.rawValue), 1 / Self.depths[k], 0)
            e.setVertexBuffer(c.vertices, offset: 0, index: 0)
            e.setVertexBytes(&n, length: MemoryLayout<Numbers>.stride, index: 1)
            e.drawIndexedPrimitives(type: .triangle, indexCount: c.count, indexType: c.wide ? .uint32 : .uint16, indexBuffer: c.indices, indexBufferOffset: 0)
        }
        e.endEncoding()
        guard let blit = b.makeBlitCommandEncoder() else { return nil }
        let p = Int(at.w)
        // (Without the first row and column, which are never looked at: the turn's texel is there.)
        blit.copy(from: work, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 1, y: 1, z: 0), sourceSize: MTLSize(width: size - 1, height: size - 1, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: p % Self.columns * size + 1, y: p / Self.columns * size + 1, z: 0))
        blit.endEncoding()
        if let done { b.addCompletedHandler { done($0.status == .completed) } }
        drawn += 1
        b.commit()
        return b
    }

    // MARK: For the materials

    /// The first four maps' places, as the shaders' `sunMaps`; the fifth's is `sunWide`.
    var matrix: NSValue {
        let l = levels
        return NSValue(scnMatrix4: SCNMatrix4(m11: l[0].x, m12: l[0].y, m13: l[0].z, m14: l[0].w, m21: l[1].x, m22: l[1].y, m23: l[1].z, m24: l[1].w,
                                              m31: l[2].x, m32: l[2].y, m33: l[2].z, m34: l[2].w, m41: l[3].x, m42: l[3].y, m43: l[3].z, m44: l[3].w))
    }

    func bind(_ m: SCNMaterial) {
        let p = SCNMaterialProperty(contents: texture)
        p.mipFilter = .none; p.wrapS = .clamp; p.wrapT = .clamp
        m.setValue(p, forKey: "sunTex")
        m.setValue(NSNumber(value: Float(size)), forKey: "sunSize")
        place(m)
    }

    func place(_ m: SCNMaterial) {
        m.setValue(matrix, forKey: "sunMaps")
        m.setValue(NSValue(scnVector4: SCNVector4(levels[4].x, levels[4].y, levels[4].z, levels[4].w)), forKey: "sunWide")
        // w: its place, + 8 x whose it is, + 64 when the texel runs down; -1: none has ever given way.
        let old = turn.map { SIMD4($0.old.x, $0.old.y, $0.old.z, $0.old.w + Float(8 * $0.level + ($0.down ? 64 : 0))) } ?? SIMD4(0, 0, 0, -1)
        m.setValue(NSValue(scnVector4: SCNVector4(old.x, old.y, old.z, old.w)), forKey: "sunOld")
        if AlpsShaders.eyeApart { m.setValue(NSValue(scnVector3: SCNVector3(eye.x, eye.y, eye.z)), forKey: "sunEye") }
    }

    private static let library: MTLLibrary? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        do { return try device.makeLibrary(source: source, options: nil) } catch {
            #if DEBUG
            print("alps failed: the sun maps' shaders did not compile: \(error)")
            #endif
            return nil
        }
    }()

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Numbers { float4 right, up, sun, origin, cut, other; };
    struct Out { float4 position [[position]]; float2 uv; float h; };

    vertex Out al_sun_vertex(uint id [[vertex_id]], constant float *v [[buffer(0)]], constant Numbers &n [[buffer(1)]]) {
        int stride = int(n.other.x), kind = int(n.other.y);
        constant float *p = v + int(id) * stride;
        float3 q = float3(p[0], p[1], p[2]);
        Out o;
        o.uv = float2(0.0);
        bool gone = false;
        if (kind != 0) {
            o.uv = float2(p[6], p[7]);
            float2 foot = float2(p[10], p[11]);
            // A picture's corners stand to the side of its foot along x: turned here to face the sun, and seen from its side.
            if (kind == 3) {
                float2 s = normalize(n.sun.xz);
                q.xz = foot + float2(s.y, -s.x) * (q.x - foot.x);
                float k = floor(fract((atan2(s.y, s.x) + p[13]) * 0.15915494 + 1.0) * 6.0 + 0.5);
                o.uv.x += (k > 5.5 ? 0.0 : k) * p[8];
            }
            float d = length(foot + n.origin.xz - n.cut.xy);
            float far = n.cut.w;
            // Each tuft has a distance of its own, as in the plants' shader (`alHash` there).
            if (kind == 4) {
                float2 a = foot * 7.31 + 1.7;
                float3 b = fract(float3(a.xyx) * 0.1031);
                b += dot(b, b.yzx + 33.33);
                far *= (0.42 + 0.58 * fract((b.x + b.y) * b.z)) * 0.88;
            }
            gone = d < n.cut.z || d >= far;
        }
        float3 w = q + n.origin.xyz;
        float2 at = (float2(dot(w, n.right.xyz), dot(w, n.up.xyz)) - float2(n.right.w, n.up.w)) * n.origin.w;
        o.position = gone ? float4(-9.0, -9.0, 0.5, 1.0) : float4(at, 0.5, 1.0);
        o.h = (dot(w, n.sun.xyz) - n.sun.w) * n.other.z * 0.5 + 0.5;
        return o;
    }
    fragment float4 al_sun_solid(Out in [[stage_in]]) { return float4(saturate(in.h)); }
    fragment float4 al_sun_leaf(Out in [[stage_in]], texture2d<float> leaf [[texture(0)]]) {
        constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
        if (leaf.sample(s, in.uv).a < 0.44) { discard_fragment(); }
        return float4(saturate(in.h));
    }
    """
}

extension AlpsShaders {
    /// `alSun`: how much of the sun reaches a place, 0-1, from `AlpsSunMap`. Needs `lib`.
    ///
    /// Sixteen texels round the spot are compared, not averaged before (their heights mean nothing in between). Close under
    /// what shades it an edge is drawn from the four in the middle; further from it, from all of them: a rail's shadow is
    /// crisp, a treetop's soft, as the sun's own width makes them.
    static let sunLib: String = {
        func v(_ a: SIMD3<Float>) -> String { "float3(\(a.x), \(a.y), \(a.z))" }
        func list(_ a: [Float]) -> String { a.map { "\($0)" }.joined(separator: ", ") }
        return """

        #ifndef AL_SUNLIB
        #define AL_SUNLIB
        #define AL_SR \(v(AlpsWeather.sunRight))
        #define AL_SU \(v(AlpsWeather.sunUp))
        static inline float alSunAt(texture2d<float> m, float4 at, float H, float Z, float N, float3 p, float3 n, float push) {
            if (at.w < -0.5) { return 1.0; }
            constexpr sampler g(filter::nearest, address::clamp_to_edge);
            float tx = 2.0 * H / N;
            // Off the surface by what the texels round it span: further the more it leans from the sun.
            float lean = 1.0 - saturate(dot(n, AL_SUN));
            p += n * (tx * (0.7 + 1.9 * lean)) + AL_SUN * (tx * 0.6 + push + Z * 3e-5);
            float2 st = float2(dot(p, AL_SR) - at.x, at.y - dot(p, AL_SU)) / tx + 0.5 * N;
            st = clamp(st, 3.0, N - 3.0);
            float h = (dot(p, AL_SUN) - at.z) / Z * 0.5 + 0.5;
            float2 b = floor(st - 0.5), f = st - 0.5 - b;
            float2 o = float2(fmod(at.w, 3.0), floor(at.w / 3.0)) * N, k = 1.0 / float2(N * 3.0, N * 2.0);
            float4 a = m.gather(g, (o + b) * k), c = m.gather(g, (o + b + float2(2.0, 0.0)) * k);
            float4 d = m.gather(g, (o + b + float2(0.0, 2.0)) * k), e = m.gather(g, (o + b + 2.0) * k);
            float4 la = step(a, h), lc = step(c, h), ld = step(d, h), le = step(e, h);
            // (gather's order: x lower left, y lower right, z upper right, w upper left, rows counted downwards.)
            float r0 = la.w * (1.0 - f.x) + la.z + lc.w + lc.z * f.x;
            float r1 = la.x * (1.0 - f.x) + la.y + lc.x + lc.y * f.x;
            float r2 = ld.w * (1.0 - f.x) + ld.z + le.w + le.z * f.x;
            float r3 = ld.x * (1.0 - f.x) + ld.y + le.x + le.y * f.x;
            float soft = (r0 * (1.0 - f.y) + r1 + r2 + r3 * f.y) / 9.0;
            float crisp = mix(mix(la.y, lc.x, f.x), mix(ld.z, le.w, f.x), f.y);
            float4 mid = float4(a.y, c.x, d.z, e.w), sh = 1.0 - float4(la.y, lc.x, ld.z, le.w);
            float over = dot(max(mid - h, 0.0), sh) / max(dot(sh, float4(1.0)), 1.0) * 2.0 * Z;
            return mix(crisp, soft, saturate(0.25 + over / (tx * 90.0)));
        }
        // One map's word, mixed with that of the map it takes over from (`AlpsSunMap.Turn`).
        static inline float alSunOf(int k, texture2d<float> m, float4x4 maps, float4 wide, float4 old, float H, float Z, float N, float3 p, float3 n, float push) {
            float s = alSunAt(m, k < 4 ? maps[k] : wide, H, Z, N, p, n, push);
            int w = int(old.w + 0.5);
            if (old.w > -0.5 && ((w >> 3) & 7) == k) {
                float f = m.read(uint2(0)).r;
                f = w >= 64 ? 1.0 - f : f;
                if (f < 0.999) { s = mix(alSunAt(m, float4(old.xyz, float(w & 7)), H, Z, N, p, n, push), s, f); }
            }
            return s;
        }
        static inline float alSun(texture2d<float> m, float4x4 maps, float4 wide, float4 old, float N, float3 p, float3 n, float3 eye, float push) {
            const float H[5] = { \(list(AlpsSunMap.halves)) };
            const float Z[5] = { \(list(AlpsSunMap.depths)) };
            float2 q = abs(float2(dot(p - eye, AL_SR), dot(p - eye, AL_SU)));
            float d = max(q.x, q.y);
            int k = 0;
            while (k < 5 && d > H[k] * \(AlpsSunMap.fades.to)) { k += 1; }
            if (k > 4) { return 1.0; }
            float s = alSunOf(k, m, maps, wide, old, H[k], Z[k], N, p, n, push);
            float t = alS(H[k] * \(AlpsSunMap.fades.from), H[k] * \(AlpsSunMap.fades.to), d);
            if (t > 0.0) { s = mix(s, k < 4 ? alSunOf(k + 1, m, maps, wide, old, H[k + 1], Z[k + 1], N, p, n, push) : 1.0, t); }
            return s;
        }
        #endif

        """
    }()

    static let sunArgs = """
    texture2d<float> sunTex;
    float4x4 sunMaps;
    float4 sunWide;
    float4 sunOld;
    float sunSize;

    """ + (eyeApart ? "float3 sunEye;\n" : "")

    /// Development (`AlpsDebugShots`): the camera stands still while the world is drawn for a rider who goes on.
    static let eyeApart: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-alpsWalk")
        #else
        false
        #endif
    }()

    /// Whether SceneKit lets a material work out its own sunlight the way `sunLight` counts on. The hook is documented, but what
    /// it is handed is not, and may differ from one iOS to another: so it is tried, once, on three small squares. Where it
    /// fails the shade is taken off the surface's colour instead: right in full sun and in full shade by eye, if not by the book.
    static let hasLightHook: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-alpsNoLightHook") { return false }
        #endif
        guard let device = MTLCreateSystemDefaultDevice() else { return false }
        let scene = SCNScene(), camera = SCNNode(), sun = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 1.5
        camera.position = SCNVector3(0, 0, 5)
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 600
        scene.rootNode.addChildNode(camera); scene.rootNode.addChildNode(sun)
        // SceneKit's own light, then ours with all, half and none of the sun: one above the other.
        for (k, share) in [nil, 1, 0.5, 0].enumerated() as EnumeratedSequence<[Double?]> {
            let m = SCNMaterial(), n = SCNNode(geometry: SCNPlane(width: 3, height: 0.75))
            m.lightingModel = .physicallyBased
            m.diffuse.contents = UIColor(white: 0.7, alpha: 1)
            m.roughness.contents = 1.0
            if let share { m.shaderModifiers = [.surface: "_surface.shininess = \(share);", .lightingModel: sunLight] }
            n.geometry?.materials = [m]
            n.position = SCNVector3(0, 1.125 - 0.75 * Float(k), 0)
            scene.rootNode.addChildNode(n)
        }
        let r = SCNRenderer(device: device, options: nil)
        r.scene = scene; r.pointOfView = camera; r.autoenablesDefaultLighting = false
        guard let image = r.snapshot(atTime: 0, with: CGSize(width: 16, height: 16), antialiasingMode: .none).cgImage else { return false }
        var px = [UInt8](repeating: 0, count: 16 * 16 * 4)
        guard let g = CGContext(data: &px, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        g.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        // (As light, not as the picture's numbers.)
        let v = [2, 6, 10, 14].map { row in pow(Double(px[(row * 16 + 8) * 4 + 1]) / 255, 2.2) }
        let ok = v[0] > 0.02 && abs(v[1] / v[0] - 1) < 0.12 && abs(v[2] / v[0] - 0.5) < 0.12 && v[3] / v[0] < 0.06
        #if DEBUG
        print("alps: the light hook \(ok ? "works" : "FAILS"), \(v.map { String(format: "%.3f", $0) })")
        #endif
        return ok
    }()

    /// A lit material's modifiers.
    static func lit(_ own: [SCNShaderModifierEntryPoint: String], light: String = sunLight) -> [SCNShaderModifierEntryPoint: String] {
        hasLightHook ? own.merging([.lightingModel: light]) { a, _ in a } : own
    }

    /// The end of a surface stage: `wp` and `wn` the place and which way it faces. The share of the sun goes to the light
    /// stage in a field that physically based materials have no use for.
    static func sunSurface(push: String = "0.0") -> String {
        sunShare("alSun(sunTex, sunMaps, sunWide, sunOld, sunSize, wp, wn, \(eyeApart ? "sunEye" : "scn_frame.inverseViewTransform[3].xyz"), \(push))")
    }

    /// The same for a share known some other way.
    static func sunShare(_ share: String) -> String {
        "\n_surface.shininess = \(share);\n" + (hasLightHook ? "" : "_surface.diffuse.rgb *= mix(float3(0.24, 0.27, 0.33), float3(1.0), _surface.shininess);\n")
    }

    /// The sun's own light on a surface: SceneKit's (Lambert, GGX), times `alSun`. `_att` is pi times the share SceneKit's
    /// shadow map lets through, which here has the rider in it and nothing else.
    static let sunLight = """
    #pragma body
    float3 aN = _surface.normal, aV = _surface.view, aL = _light.direction;
    float aS = _light._att * _surface.shininess;
    float aNL = saturate(dot(aN, aL));
    if (aS * aNL > 0.0) {
        float3 aH = normalize(aL + aV);
        float aNH = saturate(dot(aN, aH)), aLH = saturate(dot(aL, aH)), aNV = abs(dot(aN, aV)) + 1e-4;
        float aA = max(_surface.roughness * _surface.roughness, 2e-3), aA2 = aA * aA;
        float aD = aNH * aNH * (aA2 - 1.0) + 1.0;
        aD = aA2 / (3.14159265 * aD * aD);
        float aG = 0.5 / max(aNL * sqrt(aNV * aNV * (1.0 - aA2) + aA2) + aNV * sqrt(aNL * aNL * (1.0 - aA2) + aA2), 1e-4);
        float3 aF0 = mix(float3(0.04), _surface.diffuse.rgb, _surface.metalness);
        float3 aF = aF0 + (1.0 - aF0) * pow(1.0 - aLH, 5.0);
        float3 aE = _light.intensity.rgb * (aNL * aS);
        _lightingContribution.diffuse += aE * 0.31830989;
        _lightingContribution.specular += aE * aF * (aD * aG);
    }
    """

    /// The same for leaves: they scatter light round their edges and let some through, yellower, towards the far side.
    static let leafLight = """
    #pragma body
    float3 aN = _surface.normal, aL = _light.direction;
    float aS = _light._att * _surface.shininess * 0.31830989;
    float aNL = dot(aN, aL);
    float aB = pow(saturate(dot(-_surface.view, aL)), 3.0);
    float3 aE = _light.intensity.rgb * aS;
    _lightingContribution.diffuse += aE * (saturate(aNL * 0.80 + 0.20) + float3(0.88, 0.96, 0.42) * (0.22 * saturate(0.35 - aNL) + 0.60 * aB) * _surface.fresnel);
    """
}
