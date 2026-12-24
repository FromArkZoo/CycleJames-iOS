#if DEBUG
import SceneKit
import UIKit

/// Development aid: pictures of the finished alpine world from cameras of its own, before it is handed to the scene view.
///
///     -alpsShots /abs/dir              where the pictures go
///     -alpsShotList 6500,12300:back    metres along the road, and the view: chase (default), back, side, high; or an aim of its
///                                      own, 9000:y-40_p5_f20: degrees right of the road ahead, up, and the picture's height
///     -alpsWalk 40,1.0                 instead of one picture a place: the camera stands still while the world is streamed for
///                                      a rider going on up the road, so many frames, so many metres apart. Whatever changes
///                                      from one picture to the next is a pop or a slide; nothing else in them moves.
///     -alpsWalkFrames 24               frames ridden from one picture to the next, 6 unless given
///     -alpsWalkBack 600                metres ridden before the first picture
///     -alpsFilm 700,0.1385             upright pictures from the moving camera, one a frame: a ride at 30 km/h, 60 a second
///     -alpsTurn 12,3                   the same with the rider standing still and looking round, frames and degrees apart
///     -alpsHoles 0,24750,40            instead of the list: rides from there to there and looks all round every so many metres, with
///                                      the sky below the horizon in pink. Whatever pink is seen is a hole in the ground: it prints
///                                      where, and keeps the picture. It rides as fast as a train and waits for what comes late;
///                                      with a fourth number, metres a frame, it rides at that pace and doesn't wait.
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
        // (As large as an iPhone 17 Pro draws it with `-alpsShotScale 2`; half that otherwise.)
        let scale = max(UserDefaults.standard.double(forKey: "alpsShotScale"), 1), size = CGSize(width: 1311 * scale, height: 603 * scale)
        let t: TimeInterval = 1
        func save(_ name: String) {
            let img = renderer.snapshot(atTime: t, with: size, antialiasingMode: .multisampling4X)
            try? img.jpegData(compressionQuality: 0.92)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".jpg"))
        }
        let up = SIMD3<Float>(0, 1, 0)
        if let p = value("-alpsHoles")?.split(separator: ",").compactMap({ Float($0) }), p.count >= 3 {
            renderer.technique = nil
            // (In the storm the far side of a valley is left out on purpose, and the haze has its colour: there only what lies lower counts.)
            scene.rootNode.enumerateHierarchy { node, _ in
                for m in node.geometry?.materials ?? [] where m.shaderModifiers?[.fragment] == AlpsShaders.skyFragment {
                    m.shaderModifiers?[.fragment] = AlpsShaders.skyFragment + "\nif (d.y < mix(-0.03, -0.3, alS(0.1, 0.4, storm))) { _output.color = float4(8.0, 0.0, 8.0, 1.0); }\n"
                }
            }
            let small = CGSize(width: 480, height: 220)
            /// How many points in ten thousand are pink.
            func pink() -> Float {
                guard let img = renderer.snapshot(atTime: t, with: small, antialiasingMode: .none).cgImage else { return -1 }
                let w = img.width, h = img.height
                var px = [UInt8](repeating: 0, count: w * h * 4)
                let c = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                c?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                let n = (0..<(w * h)).count { px[$0 * 4] > 170 && px[$0 * 4 + 2] > 170 && px[$0 * 4 + 1] < 110 }
                return Float(n) * 10_000 / Float(w * h)
            }
            var s = p[0], looks = 0, found = 0, seen = 0, late = 0
            camera.fieldOfView = 75
            frame(road.station(s).p + up * 2.2, road.station(s).ahead, t)
            while s <= p[1] {
                let c = road.station(s), ahead = simd_normalize(SIMD3(c.ahead.x, 0, c.ahead.z))
                for (h, pitch) in [(Float(2.2), Float(-24)), (7, -34)] {
                    for yaw in stride(from: Float(0), to: 360, by: 90) {
                        eye.simdPosition = c.p + up * h
                        eye.simdLook(at: eye.simdPosition + simd_quatf(angle: -yaw * .pi / 180, axis: up).act(ahead) * 20 + up * (20 * tanf(pitch * .pi / 180)), up: up, localFront: SIMD3(0, 0, -1))
                        var n = pink()
                        looks += 1
                        // (This rides far faster than anyone: what is only late in coming is no hole.)
                        var waits = 0
                        while n > 0.3, waits < 20, p.count == 3 { for _ in 0..<25 { frame(c.p + up * 2.2, ahead, t); usleep(12_000) }; n = pink(); waits += 1 }
                        if waits > 0, n <= 0.3 { late += 1 }
                        if n >= 0 { seen += 1 }
                        guard n > 0.3 else { continue }
                        found += 1
                        print(String(format: "hole %d y%d h%.0f %.1f", Int(s), Int(yaw), h, n))
                        if found < 60 { save(String(format: "hole_%05d_y%d_h%.0f", Int(s), Int(yaw), h)) }
                    }
                }
                let steps = p.count > 3 ? max(Int(p[2] / p[3]), 1) : 24
                for i in 1...steps { frame(road.station(s + p[2] * Float(i) / Float(steps)).p + up * 2.2, ahead, t); usleep(14_000) }
                s += p[2]
            }
            print("alps holes: \(found) in \(looks) looks, \(late) more only late, \(looks - seen) without a picture\nalps shots done")
            return
        }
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
            func aim(_ key: Character) -> Float? {
                view.split(separator: "_").first { $0.first == key }.flatMap { Float($0.dropFirst()) }
            }
            var at = place(s)
            camera.fieldOfView = CGFloat(aim("f") ?? 44)
            if let yaw = aim("y") {
                let a = road.station(s).ahead, turned = simd_quatf(angle: -yaw * .pi / 180, axis: up).act(simd_normalize(SIMD3(a.x, 0, a.z)))
                let from = road.station(s).p + up * (aim("h") ?? 2.2)
                at = (from, from + turned * 20 + up * (20 * tanf((aim("p") ?? 0) * .pi / 180)))
            }
            eye.simdPosition = at.eye
            eye.simdLook(at: at.target, up: up, localFront: SIMD3(0, 0, -1))
            let forward = eye.simdWorldFront
            frame(at.eye, forward, t)
            _ = renderer.snapshot(atTime: t, with: CGSize(width: 131, height: 60), antialiasingMode: .none)
            func numbers(_ flag: String) -> (Int, Float)? {
                guard let p = value(flag)?.split(separator: ","), p.count == 2, let n = Int(p[0]), let d = Float(p[1]) else { return nil }
                return (n, d)
            }
            if let (n, step) = numbers("-alpsFilm") {
                AlpsClock.frames = 0
                defer { AlpsClock.frames = nil }
                let back = value("-alpsWalkBack").flatMap { Float($0) } ?? 0, lead = Int(back / step)
                camera.fieldOfView = CGFloat(aim("f") ?? 62)
                for k in -lead..<n {
                    let q = place(s + Float(k) * step)
                    eye.simdPosition = q.eye
                    eye.simdLook(at: q.target, up: up, localFront: SIMD3(0, 0, -1))
                    AlpsClock.frames! += 1
                    frame(q.eye, eye.simdWorldFront, t)
                    if k < 0 { usleep(8000); if k % 10 == 0 { _ = renderer.snapshot(atTime: t, with: CGSize(width: 66, height: 143), antialiasingMode: .none) }; continue }
                    let img = renderer.snapshot(atTime: t, with: CGSize(width: 528, height: 1148), antialiasingMode: .multisampling4X)
                    try? img.jpegData(compressionQuality: 0.9)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(String(format: "%d_film%04d.jpg", Int(s), k)))
                }
            } else if let (n, step) = numbers("-alpsWalk") {
                // (One moment throughout: the wind and the clouds stand still too.)
                // (Six frames a picture, a tenth of a second: 0.83 m apart is 30 km/h.)
                AlpsClock.frames = 0
                defer { AlpsClock.frames = nil }
                let each = value("-alpsWalkFrames").flatMap { Int($0) } ?? 6
                // (What went wrong on the way there shows only after a ride: twice as fast, no pictures.)
                let back = value("-alpsWalkBack").flatMap { Float($0) } ?? 0, lead = Int(back / 0.277)
                for i in 0..<lead {
                    let q = place(s - back + Float(i) * 0.277)
                    AlpsClock.frames! += 2; frame(q.eye, simd_normalize(q.target - q.eye), t); usleep(9_000)
                    if i % 20 == 0 { _ = renderer.snapshot(atTime: t, with: CGSize(width: 131, height: 60), antialiasingMode: .none) }
                }
                for k in 0..<n {
                    // Streaming builds on other threads: here it gets the time a slow rider would give it.
                    for i in 0..<each {
                        let q = place(s + (Float(k) + Float(i + 1 - each) / Float(each)) * step)
                        AlpsClock.frames! += 1; frame(q.eye, simd_normalize(q.target - q.eye), t); usleep(12_000)
                    }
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
