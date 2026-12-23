#if DEBUG
import SceneKit
import UIKit

/// Development aid: pictures of the finished alpine world from cameras of its own, before it is handed to the scene view.
///
///     -alpsShots /abs/dir              where the pictures go
///     -alpsShotList 6500,12300:back    metres along the road, and the view: chase (default), back, side, high
///     -alpsWalk 40,1.0                 instead of one picture a place: the camera stands still while the world is streamed for
///                                      a rider going on up the road, so many frames, so many metres apart. Whatever changes
///                                      from one picture to the next is a pop or a slide; nothing else in them moves.
///     -alpsTurn 12,3                   the same with the rider standing still and looking round, frames and degrees apart
enum AlpsDebugShots {
    private static func value(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func run(scene: SCNScene, road: AlpsRoad, post: SCNTechnique?, configure: (SCNCamera) -> Void,
                    frame: (_ camera: SIMD3<Float>, _ forward: SIMD3<Float>, _ time: TimeInterval) -> Void) {
        guard let dir = value("-alpsShots"), let device = MTLCreateSystemDefaultDevice() else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let renderer = SCNRenderer(device: device, options: nil), eye = SCNNode(), camera = SCNCamera()
        renderer.scene = scene
        renderer.autoenablesDefaultLighting = false
        renderer.technique = post
        configure(camera)
        camera.fieldOfView = 44
        camera.projectionDirection = .vertical
        eye.camera = camera
        scene.rootNode.addChildNode(eye)
        renderer.pointOfView = eye
        defer { eye.removeFromParentNode() }
        let size = CGSize(width: 1311, height: 603)
        let t: TimeInterval = 1
        func save(_ name: String) {
            let img = renderer.snapshot(atTime: t, with: size, antialiasingMode: .multisampling4X)
            try? img.jpegData(compressionQuality: 0.92)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".jpg"))
        }
        let up = SIMD3<Float>(0, 1, 0)
        for item in (value("-alpsShotList") ?? "6500").split(separator: ",") {
            let bits = item.split(separator: ":"), s = Float(bits[0]) ?? 0, view = bits.count > 1 ? String(bits[1]) : "chase"
            func place(_ s: Float) -> (eye: SIMD3<Float>, target: SIMD3<Float>) {
                let a = road.station(s - 6), b = road.station(s + 16), c = road.station(s)
                switch view {
                case "back": return (road.station(s + 6).p + up * 2.4, road.station(s - 40).p + up * 2)
                case "side": return (c.p + up * 2.2, c.p + c.right * 20 + up * 2.6)
                case "high": return (road.station(s - 30).p + up * 26, road.station(s + 40).p)
                default: return (a.p + up * 2.3, b.p + up * 1.3)
                }
            }
            let at = place(s)
            eye.simdPosition = at.eye
            eye.simdLook(at: at.target, up: up, localFront: SIMD3(0, 0, -1))
            let forward = eye.simdWorldFront
            frame(at.eye, forward, t)
            _ = renderer.snapshot(atTime: t, with: CGSize(width: 131, height: 60), antialiasingMode: .none)
            func numbers(_ flag: String) -> (Int, Float)? {
                guard let p = value(flag)?.split(separator: ","), p.count == 2, let n = Int(p[0]), let d = Float(p[1]) else { return nil }
                return (n, d)
            }
            // (One moment throughout: the wind and the clouds stand still too.)
            if let (n, step) = numbers("-alpsWalk") {
                for k in 0..<n {
                    let q = place(s + Float(k) * step)
                    // Streaming builds on other threads: here it gets the time a slow rider would give it.
                    for _ in 0..<6 { frame(q.eye, simd_normalize(q.target - q.eye), t); usleep(12_000) }
                    save(String(format: "%d_%@_walk%03d", Int(s), view, k))
                }
            } else if let (n, step) = numbers("-alpsTurn") {
                for k in 0..<n {
                    let a = simd_quatf(angle: Float(k) * step * .pi / 180, axis: up)
                    frame(at.eye, a.act(forward), t)
                    save(String(format: "%d_%@_turn%03d", Int(s), view, k))
                }
            } else {
                save("\(Int(s))_\(view)")
            }
        }
        print("alps shots done")
    }
}
#endif
