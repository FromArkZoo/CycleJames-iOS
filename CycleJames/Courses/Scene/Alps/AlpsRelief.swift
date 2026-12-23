import Metal
import simd

/// The far mountains' relief as pictures: which way every cell of a height raster faces, and whether it stands out from the
/// land round it. The far land's mesh takes a point every 40 to 160 m; its ribs and gullies are in here.
enum AlpsRelief {
    /// Red and green: the normal's x and z, 0.5 none; blue: above (light) or below the mean of what lies three cells away.
    static func map(_ r: HeightRaster, device: MTLDevice) -> MTLTexture? {
        guard let library, let f = library.makeFunction(name: "al_relief"), let state = try? device.makeComputePipelineState(function: f),
              let heights = r.values.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: r.cols, height: r.rows, mipmapped: true)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let out = device.makeTexture(descriptor: d), let b = device.makeCommandQueue()?.makeCommandBuffer(), let e = b.makeComputeCommandEncoder() else { return nil }
        var size = SIMD2<Int32>(Int32(r.cols), Int32(r.rows)), cell = Float(r.cellM)
        e.setComputePipelineState(state)
        e.setBuffer(heights, offset: 0, index: 0)
        e.setBytes(&size, length: 8, index: 1)
        e.setBytes(&cell, length: 4, index: 2)
        e.setTexture(out, index: 0)
        let w = state.threadExecutionWidth, h = max(state.maxTotalThreadsPerThreadgroup / w, 1)
        e.dispatchThreadgroups(MTLSize(width: (r.cols + w - 1) / w, height: (r.rows + h - 1) / h, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        e.endEncoding()
        guard let blit = b.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: out)
        blit.endEncoding()
        b.commit()
        b.waitUntilCompleted()
        return b.status == .completed ? out : nil
    }

    private static let library: MTLLibrary? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        do { return try device.makeLibrary(source: source, options: nil) } catch {
            #if DEBUG
            print("alps failed: the relief's shader did not compile: \(error)")
            #endif
            return nil
        }
    }()

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void al_relief(device const float *h [[buffer(0)]], constant int2 &size [[buffer(1)]], constant float &cell [[buffer(2)]],
                          texture2d<float, access::write> out [[texture(0)]], uint2 id [[thread_position_in_grid]]) {
        int2 p = int2(id);
        if (p.x >= size.x || p.y >= size.y) { return; }
        #define AT(i, j) h[clamp(p.y + (j), 0, size.y - 1) * size.x + clamp(p.x + (i), 0, size.x - 1)]
        float3 n = normalize(float3(AT(-1, 0) - AT(1, 0), 2.0 * cell, AT(0, -1) - AT(0, 1)));
        float ring = (AT(-3, 0) + AT(3, 0) + AT(0, -3) + AT(0, 3) + AT(-2, -2) + AT(2, -2) + AT(-2, 2) + AT(2, 2)) / 8.0;
        float stands = (AT(0, 0) - ring) / (3.0 * cell);
        float4 v = float4(n.x * 0.5 + 0.5, n.z * 0.5 + 0.5, saturate(stands * 1.6 + 0.5), 1.0);
        out.write(select(v, float4(0.5, 0.5, 0.5, 1.0), isnan(v)), id);
    }
    """
}
