import SwiftUI

// Adapted from the optics of LeiBox GlassLens and engine.ts (MIT,
// Bilal Abdullah Gürşen). Map the output pixel back into the original
// artwork. A continuous field avoids cutting strokes into concentric strips.
extension NavigationLens {
    struct Ray {
        let point: CGPoint
        let spread: CGVector
    }

    func ray(at point: CGPoint) -> Ray? {
        let radius = min(frame.width, frame.height) * 0.5
        guard strength > 0, radius > 0, baseHeight > 0 else { return nil }
        let dx = point.x - frame.midX, dy = point.y - frame.midY
        // Normal to the nearest point on the capsule's centre line.
        let x = dx - min(frame.width / 2 - radius, max(radius - frame.width / 2, dx))
        let y = dy - min(frame.height / 2 - radius, max(radius - frame.height / 2, dy))
        let distance = (x * x + y * y).squareRoot()
        let depth = radius - distance
        guard depth > 0 else { return nil }

        let zoom = Self.magnification(depth: depth, width: frame.width, height: baseHeight, strength: strength)
        let centre = CGPoint(x: frame.midX + dx / zoom, y: frame.midY + dy / zoom)
        // Extend the curved ends' refraction without increasing the peak
        // displacement or colour separation, or changing the central zoom.
        let band = min(radius, Self.bandWidth(height: baseHeight, strength: strength))
        let refractionWidth = min(radius, band * 1.18)
        guard depth < refractionWidth, x != 0 else { return Ray(point: centre, spread: .zero) }

        // Ease the bend and dispersion to zero on both sides of the bevel.
        // The angles at the two ends are opposite, so their spectra mirror.
        let t = depth / refractionWidth
        let arc = 4 * t * (1 - t) * x / distance
        let amount = strength * band * arc * arc / distance
        return Ray(point: CGPoint(x: centre.x - x * amount * 0.16, y: centre.y - y * amount * 0.16),
                   spread: CGVector(dx: x * amount * 0.15, dy: y * amount * 0.15))
    }
}

struct LensBitmap {
    private typealias Pixel = SIMD4<UInt8>
    private let input: CGContext
    private let scale: CGFloat
    private let background: Float

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    @MainActor
    init?(_ artwork: some View, size: CGSize, scale: CGFloat, scheme: ColorScheme) {
        guard size.width > 0, size.height > 0, scale > 0,
              let context = Self.bitmap(width: Int(ceil(size.width * scale)),
                                        height: Int(ceil(size.height * scale))) else { return nil }
        let renderer = ImageRenderer(content: artwork.environment(\.colorScheme, scheme))
        renderer.proposedSize = ProposedViewSize(size)
        renderer.scale = scale
        renderer.render(rasterizationScale: scale) { _, draw in
            context.scaleBy(x: scale, y: scale)
            draw(context)
        }
        input = context
        self.scale = scale
        background = scheme == .dark ? 0.20 : 0.94
    }

    func refracted(by lens: NavigationLens) -> CGImage? {
        let width = input.width, height = input.height
        let region = lens.frame.intersection(CGRect(x: 0, y: 0, width: CGFloat(width) / scale,
                                                    height: CGFloat(height) / scale))
        guard lens.strength > 0, lens.baseHeight > 0, !region.isEmpty else { return input.makeImage() }
        guard let output = Self.bitmap(width: width, height: height),
              let src = input.data?.assumingMemoryBound(to: Pixel.self),
              let dst = output.data?.assumingMemoryBound(to: Pixel.self) else { return nil }
        dst.update(from: src, count: width * height)

        // Bilinear sampling, in pixel-centre coordinates at the display scale.
        @inline(__always) func sample(_ x: CGFloat, _ y: CGFloat) -> SIMD4<Float> {
            let u = min(CGFloat(width - 1), max(0, x * scale - 0.5))
            let v = min(CGFloat(height - 1), max(0, y * scale - 0.5))
            let i = Int(u), j = Int(v)
            let a = j * width, b = min(j + 1, height - 1) * width
            let k = min(i + 1, width - 1)
            let fx = Float(u - CGFloat(i)), fy = Float(v - CGFloat(j))
            let top = SIMD4<Float>(src[a + i]) * (1 - fx) + SIMD4<Float>(src[a + k]) * fx
            let bottom = SIMD4<Float>(src[b + i]) * (1 - fx) + SIMD4<Float>(src[b + k]) * fx
            return top * (1 - fy) + bottom * fy
        }

        // Between the two curved ends every pixel on a scanline shares the
        // same depth. Compute its projection once, reserving the full ray and
        // colour separation for the caps, even when the lens spans two labels.
        let midX = lens.frame.midX, midY = lens.frame.midY
        let radius = lens.frame.height / 2
        let straightHalfWidth = max(0, lens.frame.width / 2 - radius)
        let columns = Int(region.minX * scale)..<min(width, Int(ceil(region.maxX * scale)))
        for row in Int(region.minY * scale)..<min(height, Int(ceil(region.maxY * scale))) {
            let py = (CGFloat(row) + 0.5) / scale
            let depth = radius - abs(py - midY)
            guard depth > 0 else { continue }
            let zoom = NavigationLens.magnification(depth: depth, width: lens.frame.width,
                                                     height: lens.baseHeight, strength: lens.strength)
            let sourceY = midY + (py - midY) / zoom
            for col in columns {
                let px = (CGFloat(col) + 0.5) / scale
                if abs(px - midX) < straightHalfWidth {
                    let pixel = sample(midX + (px - midX) / zoom, sourceY)
                    dst[row * width + col] = Pixel(clamping: SIMD4<Int32>(pixel + 0.5))
                    continue
                }
                guard let ray = lens.ray(at: CGPoint(x: px, y: py)) else { continue }
                let x = ray.point.x, y = ray.point.y
                let green = sample(x, y)
                var color = green
                if abs(ray.spread.dx) * scale > 0.02 {
                    let red = sample(x - ray.spread.dx, y - ray.spread.dy)
                    let blue = sample(x + ray.spread.dx, y + ray.spread.dy)
                    // Alpha is coverage, not a fourth wavelength. Preserve the
                    // backdrop through unoccupied channels, including black type.
                    let alpha = max(red.w, green.w, blue.w)
                    let coverage = SIMD4(red.w, green.w, blue.w, alpha)
                    color = SIMD4(red.x, green.y, blue.z, alpha) + (alpha - coverage) * background
                }
                dst[row * width + col] = Pixel(clamping: SIMD4<Int32>(color + 0.5))
            }
        }
        return output.makeImage()
    }
}
