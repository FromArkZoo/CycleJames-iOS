import SwiftUI
import SceneKit
import QuartzCore

/// Development-only entry point that opens straight into the 3D scene with a
/// scripted rider, for screenshots and visual checks in the Simulator.
///
///     -coursePreview koppenberg     course id (required)
///     -courseStartS 450             start distance along the route, m
///     -courseSpeedKph 8             constant speed; 0 = parked (camera holds)
///     -courseCadence 70             crank rpm
///     -courseCamera chase           chase | close | firstPerson | broadcast
///     -courseQuality high           high | balanced | battery | auto (what the app picks for this phone)
///     -courseAdaptive               let the tier step down live when slow,
///                                   as an automatic tier does in a ride
///     -courseCameraOrbit            parked and not riding: the idle orbit
///     -courseCameraBlend 3          mode-change blend time, s
///     -courseCameraSwitchAfter 6    switch to the next mode this long after
///                                   the world is ready (catch a blend)
///     -courseLandscape              render a landscape frame (shown rotated)
///     -courseInsets 190,300         points covered by a ride HUD at the top
///                                   and bottom (camera framing; nothing drawn)
///     -courseStats                  SceneKit statistics overlay
///     -courseShotPlan [part]        snapshot every camera mode at s = 10,
///                                   330, 590 and 1060, a mode change, the
///                                   orbit and the return from it, then show
///                                   a contact sheet; `part` limits it to a
///                                   station list ("10,590", or with a
///                                   camera, "10:chase"), blend or orbit
///     -courseRideShots 15,4         once the world shows, ride on from
///                                   -courseStartS and save a frame every 4 s
///                                   (15 of them; named with s and the lane
///                                   exposure) plus the exposure ten times a
///                                   second (ride_exposure.txt), then show a
///                                   contact sheet
///     -courseCameraSweep            ride every mode over the whole route
///                                   without drawing and report clearance
///     -courseSweepSpan 12300-12800  that sweep over one stretch only
///     -courseHUD                    frames a second, render-loop and camera numbers on screen
///     -courseShotDir /path          where the plan and sweep write files
///                                   (default: the app's Documents folder)
///
/// No-op unless `-coursePreview` is passed at launch.
struct CourseScenePreviewHost: View {
    struct Request {
        let courseID: String
        let startS: Double
        let speedKph: Double
        let cadence: Double
        let camera: CameraMode
        let quality: GraphicsQuality
        var adaptive = false
        var orbit = false
        var transitionSeconds: Double?
        var switchAfter: Double?
        var landscape = false
        var showStats = false
        var shotPlan = false
        /// "all", a station list like "10,590", "blend" or "orbit".
        var shotPlanPart = "all"
        var rideShots: (count: Int, every: Double)?
        var sweep = false
        var sweepSpan: ClosedRange<Double>?
        var shotDir: String?
        var hud = false
        var overlayInsets = EdgeInsets()
    }

    static let request: Request? = {
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        func flag(_ name: String) -> Bool {
            guard let i = args.firstIndex(of: name) else { return false }
            // Accept both "-flag" and "-flag YES/1/true".
            guard i + 1 < args.count, !args[i + 1].hasPrefix("-") else { return true }
            return ["1", "yes", "true"].contains(args[i + 1].lowercased())
        }
        guard let id = value("-coursePreview") else { return nil }
        var r = Request(
            courseID: id,
            startS: value("-courseStartS").flatMap(Double.init) ?? 0,
            speedKph: value("-courseSpeedKph").flatMap(Double.init) ?? 10,
            cadence: value("-courseCadence").flatMap(Double.init) ?? 80,
            camera: value("-courseCamera").flatMap(CameraMode.init(rawValue:)) ?? .chase,
            quality: value("-courseQuality").map(GraphicsQuality.resolved(setting:)) ?? .high
        )
        r.adaptive = flag("-courseAdaptive")
        r.orbit = flag("-courseCameraOrbit")
        r.transitionSeconds = value("-courseCameraBlend").flatMap(Double.init)
        r.switchAfter = value("-courseCameraSwitchAfter").flatMap(Double.init)
        r.landscape = flag("-courseLandscape")
        r.showStats = flag("-courseStats")
        // Takes an optional part rather than YES/NO.
        r.shotPlan = args.contains("-courseShotPlan")
        if let part = value("-courseShotPlan"), !part.hasPrefix("-") { r.shotPlanPart = part }
        if let parts = value("-courseRideShots")?.split(separator: ","), parts.count == 2,
           let n = Int(parts[0]), let every = Double(parts[1]) {
            r.rideShots = (n, every)
        }
        r.sweep = flag("-courseCameraSweep")
        if let p = value("-courseSweepSpan")?.split(separator: "-").compactMap({ Double($0) }), p.count == 2, p[0] < p[1] {
            r.sweepSpan = p[0]...p[1]
        }
        r.shotDir = value("-courseShotDir")
        r.hud = flag("-courseHUD")
        if let parts = value("-courseInsets")?.split(separator: ",").compactMap({ Double($0) }), parts.count == 2 {
            r.overlayInsets = EdgeInsets(top: parts[0], leading: 0, bottom: parts[1], trailing: 0)
        }
        return r
    }()

    let request: Request
    @State private var bundle: CourseBundle?
    @State private var error: String?
    @State private var progressLabel = "Loading"
    @State private var camera: CameraMode
    @State private var driver: PreviewDriver?
    @State private var scnView: SCNView?
    @State private var world: CourseWorld?
    @State private var report: String?
    @State private var sheet: [(String, UIImage)] = []
    @State private var planStatus = ""
    @State private var coordinator: CourseSceneView.Coordinator?
    @State private var hudText = ""
    // @State, not let: RootView re-creates this struct whenever it
    // re-renders, and a fresh mailbox each time would leave the scene
    // reading one the driver never writes.
    @State private var stateBox = RideStateBox()

    init(request: Request) {
        self.request = request
        _camera = State(initialValue: request.camera)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let bundle {
                GeometryReader { geo in
                    scene(bundle)
                        .frame(
                            width: request.landscape ? geo.size.height : geo.size.width,
                            height: request.landscape ? geo.size.width : geo.size.height
                        )
                        .rotationEffect(.degrees(request.landscape ? 90 : 0))
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                .ignoresSafeArea()
            }
            if let error {
                Text(error).foregroundStyle(.red).padding()
            } else if !progressLabel.isEmpty {
                Text(progressLabel).foregroundStyle(.white).padding()
            } else if !planStatus.isEmpty {
                Text(planStatus).font(.caption2.monospaced()).foregroundStyle(.yellow).padding(.top, 50).padding(.leading)
            }
            if request.hud {
                Text(hudText).font(.caption2.monospaced()).foregroundStyle(.yellow)
                    .padding(4).background(.black.opacity(0.5)).padding(.top, 70).padding(.leading)
            }
            if !sheet.isEmpty {
                ContactSheet(items: sheet)
            } else if let report {
                ScrollView {
                    Text(report).font(.system(size: 9, design: .monospaced)).foregroundStyle(.white)
                        .padding(8)
                }
                .background(.black.opacity(0.7))
            }
        }
        .statusBarHidden()
        .task {
            do {
                let id = request.courseID
                let loaded = try await Task.detached { try CourseBundle.load(id: id) }.value
                let d = PreviewDriver(route: loaded.route, request: request, box: stateBox)
                d.start()
                driver = d
                bundle = loaded
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func scene(_ bundle: CourseBundle) -> some View {
        CourseSceneView(
            bundle: bundle,
            stateBox: stateBox,
            cameraMode: camera,
            quality: request.quality,
            adaptsQuality: request.adaptive,
            onProgress: { _, label in progressLabel = label },
            onReady: {
                progressLabel = ""
                Task { await afterReady() }
            },
            onError: { error = $0.localizedDescription },
            overlayInsets: request.overlayInsets,
            debug: CourseSceneDebug(
                showsStatistics: request.showStats,
                transitionSeconds: request.transitionSeconds,
                onView: { scnView = $0 },
                onAttach: { world = $0 },
                onCoordinator: { coordinator = $0 }
            )
        )
        .onTapGesture { camera = camera.next }
    }

    // MARK: Scripted checks

    /// The app's Documents folder always, plus `-courseShotDir` when given
    /// (the Simulator can usually write straight to a folder on the Mac).
    private var outputDirectories: [URL] {
        var dirs = [FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("camera-shots", isDirectory: true)]
        if let dir = request.shotDir { dirs.append(URL(fileURLWithPath: dir, isDirectory: true)) }
        return dirs
    }

    /// Development read-out, polled from the main thread (approximate by design).
    @MainActor
    private func runHUD() async {
        var counted = (time: CACurrentMediaTime(), frames: coordinator?.frameCount ?? 0), shown = counted, lately: [Double] = [], slowest = Double.infinity
        let started = CACurrentMediaTime()
        while !Task.isCancelled {
            // For the console: frames a second over each five.
            let now = CACurrentMediaTime(), frames = coordinator?.frameCount ?? 0
            if now - counted.time >= 5 {
                print(String(format: "preview %.1f fps", Double(frames - counted.frames) / (now - counted.time)))
                counted = (now, frames)
            }
            // On screen: over the last second, and the slowest second since the first five.
            if now - shown.time >= 0.25 {
                lately = (lately + [Double(frames - shown.frames) / (now - shown.time)]).suffix(4)
                shown = (now, frames)
                if now - started > 5, lately.count == 4 { slowest = min(slowest, lately.reduce(0, +) / 4) }
            }
            let fps = lately.isEmpty ? 0 : lately.reduce(0, +) / Double(lately.count)
            let snap = stateBox.read()
            let cam = scnView?.pointOfView?.presentation.simdWorldPosition ?? .zero
            let pose = bundle?.route.pose(at: snap.s, lateral: snap.lateralM).position ?? .zero
            let live = coordinator?.liveQualitySteps.map(\.description).joined(separator: ", ") ?? ""
            hudText = String(
                format: "%.0f FPS, slowest %.0f, %@\nplaying %@  frames %d  s %.1f  run %@  mode %@\ncam-rider %.2f m  dy %.2f m  exposure %+.2f EV%@",
                fps, slowest.isFinite ? slowest : 0, request.quality.rawValue, (scnView?.isPlaying ?? false) ? "yes" : "no", coordinator?.frameCount ?? -1, snap.s,
                snap.isRunning ? "yes" : "no", camera.rawValue, simd_distance(cam, pose), cam.y - pose.y,
                coordinator?.exposureEV ?? 0, live.isEmpty ? "" : "\nlive: " + live
            )
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    @MainActor
    private func afterReady() async {
        if request.hud { Task { await runHUD() } }
        if ProcessInfo.processInfo.arguments.contains("-courseGPUTime"), let scnView {
            try? await Task.sleep(for: .seconds(3))
            await Self.timeGPU(scnView)
        }
        if let after = request.switchAfter {
            try? await Task.sleep(for: .seconds(after))
            camera = camera.next
        }
        if request.sweep, let world {
            let aspect: Float = request.landscape ? 2.16 : 0.46
            planStatus = "sweeping"
            let text = await CameraSweep.run(world: world, aspect: aspect, span: request.sweepSpan)
            write(text, to: "camera_sweep\(request.landscape ? "_landscape" : "").txt")
            if !request.shotPlan { report = text }
        planStatus = "sweep done"
        }
        if request.shotPlan, let scnView, let driver {
            await runShotPlan(view: scnView, driver: driver)
        }
        if let ride = request.rideShots, let scnView, let driver {
            await runRideShots(view: scnView, driver: driver, count: ride.count, every: ride.every)
        }
    }

    /// The lane exposure on the move: rides on from the start, saving a
    /// frame every `every` seconds and the exposure every tenth of one.
    @MainActor
    private func runRideShots(view: SCNView, driver: PreviewDriver, count: Int, every: Double) async {
        driver.place(at: request.startS, arrivingIn: 0)
        let start = CACurrentMediaTime()
        var trace = "t_s s_m exposure_ev\n"
        var taken: [(String, UIImage)] = []
        for i in 0..<count {
            let due = start + every * Double(i + 1)
            while CACurrentMediaTime() < due {
                try? await Task.sleep(for: .milliseconds(100))
                trace += String(format: "%.2f %.2f %.4f\n", CACurrentMediaTime() - start, stateBox.read().s,
                                coordinator?.exposureEV ?? .nan)
            }
            let name = String(format: "ride_%02d_s%.0f_ev%+.2f", i, stateBox.read().s, coordinator?.exposureEV ?? 0)
            if let image = await Self.capture(view) {
                taken.append((name, image))
                save(image, name: name)
            }
            planStatus = name
        }
        write(trace, to: "ride_exposure.txt")
        sheet = taken
    }

    @MainActor
    private func runShotPlan(view: SCNView, driver: PreviewDriver) async {
        let suffix = request.landscape ? "_land" : ""
        let settle = 2.0
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        var taken: [(String, UIImage)] = []
        func shoot(_ name: String) async {
            guard let image = await Self.capture(view) else {
                planStatus = "\(taken.count) \(name) (no image)"
                return
            }
            taken.append((name, image))
            let saved = save(image, name: name + suffix)
            planStatus = "\(taken.count) \(name)\(saved ? "" : " (not saved)")"
        }

        let part = request.shotPlanPart
        // "590" is every camera there, "590:chase" that one.
        let stations: [(s: Double, modes: [CameraMode])] = (part == "all" ? "10,330,590,1060" : part).split(separator: ",").compactMap {
            let bits = $0.split(separator: ":")
            guard let s = Double(bits[0]) else { return nil }
            return (s, bits.count > 1 ? CameraMode(rawValue: String(bits[1])).map { [$0] } ?? [] : CameraMode.allCases)
        }
        // Let the world settle (streaming, first-frame work) before the first shot.
        await wait(1)
        for (s, modes) in stations {
            for mode in modes {
                driver.place(at: s, arrivingIn: settle)
                camera = mode
                await wait(settle)
                await shoot("s\(Int(s))_\(mode.rawValue)")
            }
        }
        guard part == "all" || part == "blend" || part == "orbit" else {
            sheet = taken
            return
        }
        if part != "orbit" {
            // A mode change on the steepest ramp, caught part way.
            driver.place(at: 590, arrivingIn: settle + 0.6)
            camera = .chase
            await wait(settle)
            camera = .broadcast
            await wait(0.3)
            await shoot("blend_chase_to_broadcast_0.3s")
            await wait(0.3)
            await shoot("blend_chase_to_broadcast_0.6s")
            await wait(0.3)
            await shoot("blend_chase_to_broadcast_0.9s")
            // Into rider view: the head must be gone before the lens reaches
            // it. Spaced over the blend time (slow it with -courseCameraBlend).
            let blend = request.transitionSeconds ?? 0.9
            driver.place(at: 590, arrivingIn: settle + blend)
            camera = .close
            await wait(settle)
            camera = .firstPerson
            var done = 0.0
            for f in [0.35, 0.7, 0.9] {
                await wait(blend * (f - done))
                done = f
                await shoot("blend_close_to_firstPerson_\(Int(f * 100))pct")
            }
            await wait(settle)
            camera = .broadcast
            await wait(blend * 0.25)
            await shoot("blend_firstPerson_to_broadcast_25pct")
        }
        guard part != "blend" else {
            sheet = taken
            return
        }
        // Paused: the idle orbit, then riding on again.
        camera = .chase
        driver.place(at: 590, arrivingIn: settle)
        await wait(settle)
        driver.setIdle(true)
        await wait(4)
        await shoot("orbit_4s")
        await wait(8)
        await shoot("orbit_12s")
        driver.setIdle(false)
        await wait(1.2)
        await shoot("resume_1.2s")
        await wait(2.8)
        await shoot("resume_4s")
        sheet = taken
    }

    /// -courseGPUTime: draws the frame on screen 40 times off it, at the view's own size with 4x MSAA, and prints how long each
    /// took from the first command to the last pixel. Unlike the Simulator's frame rate it doesn't hang on what else the Mac is doing.
    @MainActor
    private static func timeGPU(_ view: SCNView) async {
        guard let scene = view.scene, let camera = view.pointOfView, let device = view.device, let queue = device.makeCommandQueue() else { return }
        view.isPlaying = false
        view.rendersContinuously = false
        let w = Int(view.bounds.width * view.contentScaleFactor), h = Int(view.bounds.height * view.contentScaleFactor)
        func target(_ format: MTLPixelFormat, samples: Int) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private; d.sampleCount = samples
            if samples > 1 { d.textureType = .type2DMultisample }
            return device.makeTexture(descriptor: d)
        }
        guard let colour = target(.bgra8Unorm_srgb, samples: 4), let depth = target(.depth32Float, samples: 4), let out = target(.bgra8Unorm_srgb, samples: 1) else { return }
        let source = RenderSource(scene: scene, camera: camera, device: device, technique: view.technique)
        nonisolated(unsafe) let targets = (colour, depth, out, queue)
        let (times, busy): ([Double], [Double]) = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let renderer = SCNRenderer(device: source.device, options: nil)
                renderer.scene = source.scene
                renderer.pointOfView = source.camera
                renderer.technique = source.technique
                var ms: [Double] = [], own: [Double] = []
                for k in 0..<44 {
                    let began = CACurrentMediaTime()
                    let p = MTLRenderPassDescriptor()
                    p.colorAttachments[0].texture = targets.0; p.colorAttachments[0].resolveTexture = targets.2
                    p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .multisampleResolve
                    p.depthAttachment.texture = targets.1; p.depthAttachment.loadAction = .clear; p.depthAttachment.storeAction = .dontCare
                    guard let b = targets.3.makeCommandBuffer() else { continue }
                    renderer.render(atTime: CACurrentMediaTime(), viewport: CGRect(x: 0, y: 0, width: targets.2.width, height: targets.2.height), commandBuffer: b, passDescriptor: p)
                    b.commit(); b.waitUntilCompleted()
                    if k >= 4 { ms.append((CACurrentMediaTime() - began) * 1000); own.append((b.gpuEndTime - b.gpuStartTime) * 1000) }
                }
                // -courseGPUParts treesFar,road: what each kind of thing costs, hidden and shown again in turn within the same minute.
                let args = ProcessInfo.processInfo.arguments
                if let i = args.firstIndex(of: "-courseGPUParts"), i + 1 < args.count {
                    let kinds = args[i + 1].split(separator: ",").map(String.init)
                    var nodes: [String: [SCNNode]] = [:]
                    source.scene.rootNode.enumerateHierarchy { n, _ in if let k = n.name, kinds.contains(k) { nodes[k, default: []].append(n) } }
                    var cpu: [String: [Double]] = [:]
                    // Three frames on their way at a time, so that the GPU never waits and never slows its clock: milliseconds a frame.
                    func frame(_ hidden: String?, small: Bool = false) -> Double {
                        SCNTransaction.begin(); SCNTransaction.animationDuration = 0
                        for (k, list) in nodes { for n in list { n.isHidden = k == hidden || hidden == "all" } }
                        SCNTransaction.commit()
                        let slots = DispatchSemaphore(value: 3), lock = NSLock(), share = small ? 4 : 1
                        nonisolated(unsafe) var ends: [Double] = []
                        var encoding = 0.0
                        for _ in 0..<22 {
                            slots.wait()
                            guard let b = targets.3.makeCommandBuffer() else { slots.signal(); continue }
                            let p = MTLRenderPassDescriptor()
                            p.colorAttachments[0].texture = targets.0; p.colorAttachments[0].resolveTexture = targets.2
                            p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .multisampleResolve
                            p.depthAttachment.texture = targets.1; p.depthAttachment.loadAction = .clear; p.depthAttachment.storeAction = .dontCare
                            let t0 = CACurrentMediaTime()
                            defer { encoding += CACurrentMediaTime() - t0 }
                            renderer.render(atTime: t0, viewport: CGRect(x: 0, y: 0, width: targets.2.width / share, height: targets.2.height / share), commandBuffer: b, passDescriptor: p)
                            b.addCompletedHandler { _ in lock.lock(); ends.append(CACurrentMediaTime()); lock.unlock(); slots.signal() }
                            b.commit()
                        }
                        for _ in 0..<3 { slots.wait() }
                        for _ in 0..<3 { slots.signal() }
                        cpu[hidden ?? (small ? "small" : "-"), default: []].append(encoding * 1000 / 22)
                        guard ends.count > 12 else { return .nan }
                        return (ends[ends.count - 1] - ends[5]) * 1000 / Double(ends.count - 6)
                    }
                    func middle(_ x: [Double]) -> Double { x.sorted()[x.count / 2] }
                    var whole: [Double] = [], tiny: [Double] = [], saved: [String: [Double]] = [:]
                    for _ in 0..<5 {
                        var last = frame(nil)
                        whole.append(last); tiny.append(frame(nil, small: true))
                        for k in kinds {
                            let less = frame(k), next = frame(nil)
                            saved[k, default: []].append((last + next) / 2 - less)
                            whole.append(next); last = next
                        }
                    }
                    let w = whole.sorted()
                    print(String(format: "gpu parts: whole %.1f ms (%.1f to %.1f; a sixteenth of the pixels %.1f); ", middle(whole), w[w.count / 10], w[w.count * 9 / 10], middle(tiny))
                          + kinds.map { String(format: "%@ %.1f", $0, middle(saved[$0]!)) }.joined(separator: ", ")
                          + "; encoding " + cpu.sorted { $0.key < $1.key }.map { String(format: "%@ %.1f (%d)", $0.key, middle($0.value), nodes[$0.key]?.count ?? 0) }.joined(separator: ", "))
                }
                done.resume(returning: (ms.sorted(), own.sorted()))
            }
        }
        if !times.isEmpty { print(String(format: "gpu %dx%d: fastest %.1f ms, fifth %.1f ms, median %.1f ms", w, h, times[0], times[4], times[times.count / 2]) + String(format: "; the GPU alone %.1f, %.1f, %.1f ms", busy[0], busy[4], busy[busy.count / 2])) }
        view.rendersContinuously = true
        view.isPlaying = true
    }

    /// Renders the view's scene from its camera at half resolution with an
    /// offscreen renderer on a background queue. (`SCNView.snapshot()`
    /// blocks the main thread indefinitely in the Simulator while the view is
    /// rendering continuously.) Nil if nothing comes back within 8 s.
    @MainActor
    private static func capture(_ view: SCNView) async -> UIImage? {
        guard let scene = view.scene, let camera = view.pointOfView else { return nil }
        let scale = view.contentScaleFactor * 0.5
        let size = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
        // SceneKit objects may be rendered from any thread; the wrapper only
        // tells the compiler so.
        let source = RenderSource(scene: scene, camera: camera, device: view.device, technique: view.technique)
        let box = ImageBox()
        return await withCheckedContinuation { (done: CheckedContinuation<UIImage?, Never>) in
            box.continuation = done
            DispatchQueue.global(qos: .userInitiated).async {
                let renderer = SCNRenderer(device: source.device, options: nil)
                renderer.scene = source.scene
                renderer.pointOfView = source.camera
                renderer.technique = source.technique
                box.finish(renderer.snapshot(atTime: CACurrentMediaTime(), with: size, antialiasingMode: .multisampling4X))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) { box.finish(nil) }
        }
    }

    @discardableResult
    private func save(_ image: UIImage, name: String) -> Bool {
        guard let data = image.jpegData(compressionQuality: 0.85) else { return false }
        return write(data, to: name + ".jpg")
    }

    @discardableResult
    private func write(_ text: String, to name: String) -> Bool {
        write(Data(text.utf8), to: name)
    }

    /// True when the last directory (the requested one) took the file.
    private func write(_ data: Data, to name: String) -> Bool {
        var ok = false
        for dir in outputDirectories {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            ok = (try? data.write(to: dir.appendingPathComponent(name))) != nil
        }
        return ok
    }
}

private struct RenderSource: @unchecked Sendable {
    let scene: SCNScene
    let camera: SCNNode
    let device: MTLDevice?
    let technique: SCNTechnique?
}

/// Hands one image to a continuation, from whichever side finishes first.
private final class ImageBox: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<UIImage?, Never>?

    func finish(_ image: UIImage?) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: image)
    }
}

/// Grid of labelled snapshots from the shot plan.
private struct ContactSheet: View {
    let items: [(String, UIImage)]

    var body: some View {
        GeometryReader { geo in
            let columns = 4
            let width = geo.size.width / CGFloat(columns)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 0), count: columns), spacing: 0) {
                    ForEach(items.indices, id: \.self) { i in
                        ZStack(alignment: .bottomLeading) {
                            Image(uiImage: items[i].1).resizable().scaledToFit()
                            Text(items[i].0).font(.system(size: 7)).foregroundStyle(.yellow)
                                .padding(1).background(.black.opacity(0.6))
                        }
                    }
                }
            }
            .background(.black)
        }
        .ignoresSafeArea()
    }
}

/// Moves the preview rider along the route at a constant speed.
@MainActor
private final class PreviewDriver {
    private let route: CourseRoute
    private let request: CourseScenePreviewHost.Request
    private let box: RideStateBox
    private var timer: Timer?
    private var s: Double
    private var last: CFTimeInterval = 0
    private var idle: Bool

    init(route: CourseRoute, request: CourseScenePreviewHost.Request, box: RideStateBox) {
        self.route = route
        self.request = request
        self.box = box
        self.s = request.startS
        self.idle = request.orbit
    }

    func start() {
        last = CACurrentMediaTime()
        publish()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step() }
        }
    }

    /// Jumps back so the rider reaches `target` in `seconds` at the preview speed.
    func place(at target: Double, arrivingIn seconds: Double) {
        s = max(0, target - (idle ? 0 : speed * seconds))
        last = CACurrentMediaTime()
        publish()
    }

    /// Parks the rider with the ride not running (ready / paused).
    func setIdle(_ value: Bool) {
        idle = value
        last = CACurrentMediaTime()
        publish()
    }

    private var speed: Double { idle ? 0 : request.speedKph / 3.6 }

    private func step() {
        let now = CACurrentMediaTime()
        s += speed * (now - last)
        if s >= route.length { s = request.startS }
        last = now
        publish()
    }

    private func publish() {
        box.write(RideSnapshot(
            s: s, speedMps: speed, cadenceRpm: idle ? 0 : request.cadence,
            powerW: idle ? 0 : 250, gradePct: route.grade(at: s), lateralM: 0.4,
            // Parked at speed 0 still counts as riding, so the chosen camera
            // holds still for screenshots; only -courseCameraOrbit (or the
            // shot plan's pause) is "not running".
            timestamp: CACurrentMediaTime(), isRunning: !idle
        ))
    }
}
