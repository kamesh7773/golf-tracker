import AVFoundation

/// Finds the ball lying on the ground: a small round bright spot that is there
/// just before the shot and gone afterwards.
struct TeeFinder {
    let x0, y0, width, height: Int
    let hit, unit: Double
    private let first: TrackPoint
    private var before: [[UInt8]] = [], after: [[UInt8]] = []

    init(track: Track, clipWidth: Int, clipHeight: Int) {
        let size = Double(max(clipWidth, clipHeight)), p = track.first
        unit = size / 1920; hit = p.time; first = p
        x0 = max(0, Int(p.x - 0.12 * size)); y0 = max(0, Int(p.y - 0.04 * size))
        width = min(clipWidth, Int(p.x + 0.12 * size)) - x0; height = min(clipHeight, Int(p.y + 0.2 * size)) - y0
    }

    /// Nine moments on each side are plenty, however fast the camera was.
    mutating func add(_ buffer: CVPixelBuffer, time: Double) {
        let t = time - hit
        if t > -0.6 + 0.055 * Double(before.count), t < -0.1 { before.append(crop(buffer)) }
        if t > 0.3 + 0.055 * Double(after.count), t < 0.85 { after.append(crop(buffer)) }
    }

    private func crop(_ buffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var patch = [UInt8](repeating: 0, count: width * height)
        patch.withUnsafeMutableBytes { target in
            for row in 0..<height { memcpy(target.baseAddress! + row * width, base + (row + y0) * stride + x0, width) }
        }
        return patch
    }

    func find() -> Tee? {
        guard before.count >= 3, after.count >= 3 else { return nil }
        func middle(_ list: [[UInt8]], _ i: Int) -> Int { list.map { Int($0[i]) }.sorted()[list.count / 2] }
        let old = (0..<(width * height)).map { middle(before, $0) }
        let around = blurred(old, reach: Int(35 * unit))
        // Brighter than the grass around it, and brighter than the same place later.
        // The second alone would also pick up sunny grass that a shadow moved over.
        var gone = old.indices.map { max(0, min(old[$0] - around[$0], old[$0] - middle(after, $0))) }
        var best: Tee?, bestStrength = 0.0
        for _ in 0..<40 {
            let start = gone.indices.max { gone[$0] < gone[$1] }!, peak = gone[start]
            guard peak >= 25 else { break }
            var stack = [start], area = 0.0, sx = 0.0, sy = 0.0
            var left = width, right = 0, top = height, bottom = 0
            gone[start] = 0
            while let i = stack.popLast() {
                let x = i % width, y = i / width
                area += 1; sx += Double(x); sy += Double(y)
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < width && ny < height {
                    let n = ny * width + nx
                    if gone[n] * 2 >= peak { gone[n] = 0; stack.append(n) }
                }
            }
            let w = Double(right - left + 1), h = Double(bottom - top + 1), x = sx / area + Double(x0), y = sy / area + Double(y0)
            let diameter = 2 * (area / .pi).squareRoot()
            if min(w, h) >= max(4, 6 * unit), max(w, h) <= 60 * unit, max(w, h) <= 1.5 * min(w, h), area >= 0.6 * w * h,
               y > first.y - 20 * unit, abs(x - first.x) < 120 * unit, Double(peak) * diameter > bestStrength {
                best = Tee(x: x, y: y, diameter: diameter); bestStrength = Double(peak) * diameter
            }
        }
        return best
    }

    private func blurred(_ v: [Int], reach: Int) -> [Int] {
        var sums = [Int](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height { for x in 0..<width {
            sums[(y + 1) * (width + 1) + x + 1] = v[y * width + x] + sums[y * (width + 1) + x + 1] + sums[(y + 1) * (width + 1) + x] - sums[y * (width + 1) + x]
        } }
        return (0..<(width * height)).map { i in
            let x = i % width, y = i / width
            let l = max(0, x - reach), r = min(width, x + reach + 1), t = max(0, y - reach), b = min(height, y + reach + 1)
            let all = sums[b * (width + 1) + r] - sums[t * (width + 1) + r] - sums[b * (width + 1) + l] + sums[t * (width + 1) + l]
            return all / ((r - l) * (b - t))
        }
    }
}
