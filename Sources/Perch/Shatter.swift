import CoreGraphics
import Foundation

/// The end of a taken back bubble, as Messages draws it: every pixel is pushed away from the nearest of many random
/// points, so they pile up into threads between them, which then thin out a pixel at a time.
nonisolated final class Shatter {
    static let duration = 0.36

    let width: Int, height: Int
    private struct Speck { var x, y: Float; let color: SIMD4<Float>; let life: Float }
    private var specks: [Speck] = []
    /// Which way each pixel is pushed, and how hard.
    private var push: [SIMD2<Float>]
    private var time = 0.0
    private var canvas: [UInt32]
    /// Red, green, blue and how much landed on each pixel.
    private var landed: [SIMD4<Float>]

    /// `pixels` are premultiplied RGBA, `margin` of them empty on every side. `scale` is pixels per point.
    init(pixels: [UInt32], width: Int, height: Int, scale: Float) {
        self.width = width
        self.height = height
        canvas = pixels
        landed = Array(repeating: .zero, count: pixels.count)
        // How far a pixel is from the nearest random point rises up to the line halfway to the next one. Pushing uphill
        // leads to those lines. A finer set of points roughens them.
        let coarse = Self.distances(width, height, spacing: 10.5 * scale), fine = Self.distances(width, height, spacing: 5 * scale)
        let speed = Self.noise(width, height, size: 14 * scale), bendX = Self.noise(width, height, size: 7 * scale), bendY = Self.noise(width, height, size: 7 * scale)
        let bend = 3.5 * scale
        let hill = (0..<width * height).map { i in
            let x = min(width - 1, max(0, i % width + Int((bendX[i] - 0.5) * 2 * bend))), y = min(height - 1, max(0, i / width + Int((bendY[i] - 0.5) * 2 * bend)))
            return coarse[y * width + x] + 0.22 * fine[i]
        }
        push = (0..<width * height).map { i in
            let x = i % width, y = i / width
            guard x > 0, y > 0, x < width - 1, y < height - 1 else { return .zero }
            return SIMD2(hill[i + 1] - hill[i - 1], hill[i + width] - hill[i - width]) / 2 * (0.1 + 1.5 * speed[i])
        }
        for i in pixels.indices where pixels[i] >> 24 > 40 {
            // Pixels near each other go together, the middle of the bubble first.
            let x = Float(i % width), out = abs(x / Float(width) - 0.5) * 2
            let life = 0.05 + 0.6 * bendX[i] * (0.5 + 0.5 * out) + 0.15 * out + 0.3 * .random(in: 0...1)
            specks.append(Speck(x: x, y: Float(i / width), color: SIMD4(Float(pixels[i] & 255), Float(pixels[i] >> 8 & 255), Float(pixels[i] >> 16 & 255), Float(pixels[i] >> 24)), life: life))
        }
        self.scale = scale
    }
    private let scale: Float

    /// The picture `seconds` in, which only moves forward.
    func pixels(at seconds: Double) -> [UInt32] {
        // Most of the way at once, then slowing.
        func travel(_ t: Double) -> Float { Float(1 - exp(-(t + 0.03) / 0.075)) }
        let distance = (travel(seconds) - (time == 0 ? 0 : travel(time))) * 11 * scale
        let steps = max(1, Int(distance / (0.3 * scale)) + 1), step = distance / Float(steps)
        time = max(seconds, .ulpOfOne)
        let progress = Float(seconds / Self.duration)
        let middle = SIMD2(Float(width), Float(height)) / 2, spread = distance / (11 * scale) * 0.07
        for i in landed.indices { landed[i] = .zero }
        let (w, h) = (width, height)
        specks.withUnsafeMutableBufferPointer { specks in
            push.withUnsafeBufferPointer { push in
                for i in specks.indices where specks[i].life > progress {
                    var p = SIMD2(specks[i].x, specks[i].y)
                    for _ in 0..<steps {
                        guard p.x >= 0, p.y >= 0, p.x < Float(w), p.y < Float(h) else { break }
                        p += push[Int(p.y) * w + Int(p.x)] * step
                    }
                    p += (p - middle) * spread
                    (specks[i].x, specks[i].y) = (p.x, p.y)
                    // Shared between the four pixels it lands on, or the threads would look dotted.
                    guard p.x >= 0, p.y >= 0, p.x < Float(w - 1), p.y < Float(h - 1) else { continue }
                    let x = Int(p.x), y = Int(p.y)
                    let u = p.x - Float(x), v = p.y - Float(y), at = y * w + x
                    landed[at] += specks[i].color * ((1 - u) * (1 - v))
                    landed[at + 1] += specks[i].color * (u * (1 - v))
                    landed[at + w] += specks[i].color * ((1 - u) * v)
                    landed[at + w + 1] += specks[i].color * (u * v)
                }
            }
        }
        for i in canvas.indices {
            var c = landed[i]
            // Full strength where a pixel's worth or more landed, at the average color.
            if c.w > 0 { c *= min(1, c.w / 255 * 1.1) * 255 / c.w }
            canvas[i] = UInt32(min(255, c.x)) | UInt32(min(255, c.y)) << 8 | UInt32(min(255, c.z)) << 16 | UInt32(min(255, c.w)) << 24
        }
        return canvas
    }

    /// Each pixel's distance to the nearest of a loose grid of random points.
    private static func distances(_ width: Int, _ height: Int, spacing: Float) -> [Float] {
        let columns = Int(Float(width) / spacing) + 3, rows = Int(Float(height) / spacing) + 3
        let points = (0..<columns * rows).map { i in
            SIMD2((Float(i % columns) - 1 + .random(in: 0...1)) * spacing, (Float(i / columns) - 1 + .random(in: 0...1)) * spacing)
        }
        return (0..<width * height).map { i in
            let p = SIMD2(Float(i % width), Float(i / width)), column = Int(p.x / spacing) + 1, row = Int(p.y / spacing) + 1
            var nearest = Float.infinity
            for r in max(0, row - 1)...min(rows - 1, row + 1) {
                for c in max(0, column - 1)...min(columns - 1, column + 1) {
                    let d = points[r * columns + c] - p
                    nearest = min(nearest, (d * d).sum())
                }
            }
            return nearest.squareRoot()
        }
    }

    /// Smooth random values from 0 to 1.
    private static func noise(_ width: Int, _ height: Int, size: Float) -> [Float] {
        let columns = Int(Float(width) / size) + 2, rows = Int(Float(height) / size) + 2
        let values = (0..<columns * rows).map { _ in Float.random(in: 0...1) }
        return (0..<width * height).map { i in
            let x = Float(i % width) / size, y = Float(i / width) / size, c = Int(x), r = Int(y)
            func ease(_ t: Float) -> Float { t * t * (3 - 2 * t) }
            let (u, v) = (ease(x - Float(c)), ease(y - Float(r)))
            let top = values[r * columns + c] * (1 - u) + values[r * columns + c + 1] * u
            let bottom = values[(r + 1) * columns + c] * (1 - u) + values[(r + 1) * columns + c + 1] * u
            return top * (1 - v) + bottom * v
        }
    }
}
