import AppKit
import Metal
import QuartzCore

// Port of the band and gather passes in LeiBox's Glass Theme Toggle.
// Copyright (c) 2026 Bilal Abdullah Gürşen, MIT (see LICENSE).
// https://ui.byunie.com/docs/animations/liquid-glass-theme-toggle
struct ThemeBandFrame {
    static let anticipation = 0.620
    static let sweep = 2.700
    static let duration = anticipation + sweep

    let progress: Float
    let gather: Float
    let strength: Float
    let ripplePosition: Float
    let rippleStrength: Float

    init(elapsed: TimeInterval) {
        func smoothstep(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        let pull = min(1, max(0, elapsed / Self.anticipation))
        let since = max(0, elapsed - Self.anticipation)
        let k = min(1, since / Self.sweep)
        let r = min(1, since / 0.900)
        let eased = smoothstep(pull)
        // The crest starts beyond the top edge and peeks in as the page leans.
        progress = Float(0.08 * eased + 0.92 * (1 - pow(1 - k, 2.4)))
        gather = Float(eased * pull * pow(max(0, 1 - since / 0.220), 2))
        strength = Float(eased * pow(1 - k, 1.2))
        ripplePosition = Float(1 - 0.92 * pow(1 - r, 2.4))
        rippleStrength = Float(pow(1 - r, 1.2) * smoothstep(min(1, since / 0.140)))
    }

    var front: Float { -0.2 + (1.32 + sqrt(4.6 / 28)) * progress }

    func hasReached(_ picker: CGRect, from origin: CGPoint, in size: CGSize) -> Bool {
        // Same bowed front as bandFragment, in top-left window coordinates.
        let offset = min(1, 2 * abs(picker.midX - origin.x) / size.width)
        return CGFloat(front) >= picker.midY / size.height + 0.12 * offset * offset
    }
}

// Compile once, including for the command-line release build which has no
// bundled .metallib. Only the old picture and the light are drawn here. The
// new theme remains live underneath the transparent Metal layer.
final class ThemeBandRenderer: Sendable {
    static let shared = ThemeBandRenderer()
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let hue = Float.random(in: 0..<0.4)
    let born = CACurrentMediaTime()

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "bandVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "bandFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            self.queue = queue
        } catch {
            NSLog("GitX-Pro theme band unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    // Keep the 8-bit AppKit snapshot and Metal input in premultiplied RGBA.
    // Only the CAMetalLayer output uses BGRA.
    func makeSnapshot(size: CGSize, scale: CGFloat) -> NSBitmapImageRep? {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * scale)),
                                      pixelsHigh: Int(ceil(size.height * scale)), bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        bitmap?.size = size
        return bitmap
    }

    func texture(from bitmap: NSBitmapImageRep) -> MTLTexture? {
        let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
            width: width, height: height, mipmapped: true)
        descriptor.usage = .shaderRead
        guard let pixels = bitmap.bitmapData, let texture = queue.device.makeTexture(descriptor: descriptor),
              let command = queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: bitmap.bytesPerRow)
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        command.commit()
        return texture
    }

    func draw(_ frame: ThemeBandFrame, layer: CAMetalLayer, image: MTLTexture,
              origin: CGPoint, picker: CGRect?, dark: Bool, reversing: Bool) -> MTLCommandBuffer? {
        guard let drawable = layer.nextDrawable(), let command = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let time = Float(CACurrentMediaTime() - born)
        let uniforms: [SIMD4<Float>] = [
            SIMD4(Float(layer.bounds.width), Float(layer.bounds.height), Float(origin.x), Float(origin.y)),
            SIMD4(frame.front, frame.progress, frame.gather, frame.strength),
            SIMD4(frame.ripplePosition, frame.rippleStrength, hue, time),
            SIMD4(dark ? 1 : 0, reversing ? 1 : 0, 0, 0),
            picker.map { SIMD4(Float($0.midX), Float($0.midY), Float($0.width), Float($0.height)) } ?? .zero
        ]
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(image, index: 0)
        uniforms.withUnsafeBytes {
            encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 0)
        }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        if layer.presentsWithTransaction {
            command.commit()
            command.waitUntilScheduled()
            drawable.present()
        } else {
            command.present(drawable)
            command.commit()
        }
        return command
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Vertex { float4 position [[position]]; float2 uv; };
    vertex Vertex bandVertex(uint i [[vertex_id]]) {
        float2 p = float2((i << 1) & 2, i & 2);
        return {float4(p * float2(2, -2) + float2(-1, 1), 0, 1), p};
    }

    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);

    // Lean the outgoing picture towards the pressed control. Release with
    // a short outward crest, a smaller trough and a soft chromatic wake.
    float4 lean(texture2d<float> page, float2 uv, float2 size, float2 delta, float dist,
                float span, float pull, float2 ripple) {
        float4 base = page.sample(linearSampler, uv, level(0.0));
        float reach = 1.15 * span;
        if (dist >= reach || dist < 15.0 || (pull == 0 && ripple.y == 0)) return base;
        float2 dir = delta / dist;
        float scale = clamp(span / 600.0, 0.25, 1.0);
        float field = (1.0 - smoothstep(0.6 * reach, reach, dist)) * smoothstep(15.0, 22.0, dist);
        float nearPoint = exp(-dist / (0.45 * span));
        float u = (dist / reach - ripple.x) * (2.0 * sqrt(28.0));
        float crest = exp(-u*u);
        float trough = exp(-powr(abs((u+2.6)/1.4), 2.0));
        float2 shift = 0.16 * pull * nearPoint * delta;
        shift -= dir * (22.0 * crest - 8.0 * trough) * ripple.y * scale;
        shift *= field;
        float blur = 16.0 * pull * nearPoint * nearPoint * smoothstep(48.0, 48.0 + 0.22 * span, dist);
        blur += 14.0 * ripple.y * exp(-powr(abs((0.5*u + 0.2)/0.9), 2.0));
        blur *= scale * field;
        float shown = smoothstep(0.2, 1.2, length(shift) + blur);
        if (shown == 0) return base;
        float2 p = uv + shift / size;
        float lod = log2(max(1.0, blur * page.get_width() / (5.0 * size.x)));
        float4 color = page.sample(linearSampler, p, level(lod));
        if (blur >= 0.4) {
            #pragma unroll
            for (int i=1; i<16; i++) {
                float a = i * 2.39996;
                float2 tap = float2(cos(a),sin(a)) * sqrt(i / 16.0) * blur;
                color += page.sample(linearSampler, p + tap/size, level(lod));
            }
            color /= 16.0;
        }
        float split = 2.0 * crest * ripple.y * scale * field;
        if (split > 0.3) {
            color.r = page.sample(linearSampler, p + dir*split/size, level(lod)).r;
            color.b = page.sample(linearSampler, p - dir*split/size, level(lod)).b;
        }
        return mix(base, color, shown);
    }

    float3 palette(float t, bool dark) {
        float3 a = dark ? float3(.6845,.4668,.5485) : float3(.2145,.5587,.8347);
        float3 b = dark ? float3(.3523,.3275,.4449) : float3(.258,.2285,.173);
        float3 d = dark ? float3(.8777,.2144,.525) : float3(.3511,.9302,.6401);
        // Symmetric taps at t and t ± 0.18, weights 0.50, 0.25, 0.25.
        float smooth = 0.5 + 0.5 * cos(M_PI_F * 0.18);
        return (a + b * smooth * cos(2.0 * M_PI_F * (0.5*t + d))) * 1.15;
    }

    fragment float4 bandFragment(Vertex in [[stage_in]], texture2d<float> page [[texture(0)]],
                                 constant float4 *args [[buffer(0)]]) {
        float2 size = args[0].xy, origin = args[0].zw, uv = in.uv;
        float front = args[1].x, progress = args[1].y, pull = args[1].z, strength = args[1].w;
        float hue = args[2].z, time = args[2].w;
        bool dark = args[3].x > 0, reversing = args[3].y > 0;
        // The interactive capsule stays live throughout both sweep directions.
        // Fade the displacement outside it too, or the outgoing picture will
        // refract a second copy of a glyph just beyond the rim.
        float4 track = args[4];
        float coverage = 1.0, warp = 1.0;
        if (track.w > 0.0) {
            float2 q = abs(uv * size - track.xy);
            q.x = max(0.0, q.x - 0.5 * (track.z - track.w));
            float edge = length(q) - 0.5 * track.w;
            coverage = smoothstep(-1.0, 1.0, edge);
            warp = smoothstep(1.0, 46.0, edge);
        }
        float2 delta = uv*size - origin;
        float dist = length(delta), span = min(size.x,size.y);

        // The crest travels down from the top. Its ends lag by 12% of the
        // height. Only the colour width is measured normal to the curve.
        float c = 2.0 * (uv.x - origin.x/size.x);
        float cc = clamp(c,-1.0,1.0);
        float axis = uv.y - front + 0.12 * cc * cc;
        float bend = 0.48 * cc * (1.0 - smoothstep(1.0,1.5,abs(c))) * size.y/size.x;
        float d = axis * rsqrt(1.0 + bend*bend);
        float zone = 0.6 / sqrt(28.0);
        float old = smoothstep(-zone, zone, axis);
        if (reversing) old = 1.0 - old;
        old *= coverage;
        float3 picture = 0.0;
        if (old > 0.0) {
            float4 sample = lean(page,uv,size,delta,dist,span,pull*warp,args[2].xy * float2(1.0,warp));
            picture = sample.rgb + (1.0 - sample.a) * (dark ? 1.0 : 0.11);
        }
        float band = exp(-d*d*28.0);
        float behind = max(-d,0.0);
        float trail = 0.10 * smoothstep(0.0,0.08,behind) * (1.0-smoothstep(0.12,0.65,behind));
        float mid = 4.0 * progress * (1.0-progress);
        float halo = 0.05 * mid * exp(-d*d*2.5);
        float intensity = saturate(max(band,trail) + halo*(1.0-band));
        float3 n = normalize(float3(0.0, 0.18*56.0*d*band, 1.0));
        float3 h = normalize(normalize(float3(0.35,0.55,0.9)) + float3(0,0,1));
        float fresnel = powr(1.0-saturate(n.z),3.0);
        float spec = powr(saturate(dot(n,h)),80.0);
        float y = 1.0-uv.y;
        float tone = 0.08*n.y + 0.90*y + 0.16*uv.x + 0.015*sin(12.0*uv.x+3.0*y+0.40*time);
        float3 color = palette(tone + hue + 0.04*time, dark != reversing);
        float power = 1.1 * strength * mix(0.2,1.0,mid);
        float body = intensity * power, shine = band * power * 0.15;
        float3 light = color*body + (color*fresnel*0.55 + spec*1.1)*shine;
        float alpha = saturate(body + (fresnel*0.4 + spec*0.9)*shine);
        alpha += (1.0-alpha) * 0.09 * pull * (1.0-exp(-dist/(0.45*span)));
        float veil = old * (1.0-alpha);
        return float4(light + veil*picture, alpha + veil);
    }
    """
}
