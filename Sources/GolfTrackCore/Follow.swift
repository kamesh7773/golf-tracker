import AVFoundation

/// Keeps following a ball that was already found, through the top of its flight
/// and on the way down. There it moves less than a pixel per frame, so comparing
/// with the neighbouring frames misses it. This compares with frames further away
/// in time, and only looks where the ball should be.
struct Follower {
    let x0, y0, width, height, firstFrame: Int
    let fps: Double
    /// Keeps memory under about 400 MB, so a long 4K clip does not get the app stopped on a phone.
    private var maxFrames: Int { max(60, 400_000_000 / max(1, width * height)) }
    private(set) var patches: [[UInt8]] = []
    private(set) var times: [Double] = []

    /// Room for the later part of the path, with extra space below for the way down.
    init(track: Track, clipWidth: Int, clipHeight: Int, fps: Double) {
        self.fps = fps
        let size = Double(max(clipWidth, clipHeight))
        let start = track.points[track.points.count / 3]
        let late = track.points.filter { $0.frame >= start.frame }
        let left = max(0, Int(late.map(\.x).min()! - 0.1 * size)), right = min(clipWidth, Int(late.map(\.x).max()! + 0.1 * size))
        let top = max(0, Int(late.map(\.y).min()! - 0.08 * size))
        let bottom = min(clipHeight, Int(max(late.map(\.y).max()! + 0.02 * size, track.last.y + 0.25 * size)))
        x0 = left; y0 = top; width = right - left; height = bottom - top
        firstFrame = max(0, start.frame - Int(0.5 * fps))
    }

    mutating func add(_ buffer: CVPixelBuffer, index: Int, time: Double) {
        guard index >= firstFrame, patches.count < maxFrames else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var patch = [UInt8](repeating: 0, count: width * height)
        patch.withUnsafeMutableBytes { target in
            for row in 0..<height { memcpy(target.baseAddress! + row * width, base + (row + y0) * stride + x0, width) }
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        add(patch, time: time)
    }
    mutating func add(_ patch: [UInt8], time: Double) { patches.append(patch); times.append(time) }

    func follow(_ track: Track) -> Track {
        var points = track.points
        guard points.count >= 6, !patches.isEmpty else { return track }
        let sign = brightness(points)

        for (a, b) in zip(track.points, track.points.dropFirst()) where b.frame - a.frame > 1 && a.frame >= firstFrame && b.frame - firstFrame < patches.count {
            let near = track.points.filter { abs($0.time - (a.time + b.time) / 2) < 0.2 + (b.time - a.time) / 2 }
            guard near.count >= 5 else { continue }
            for f in (a.frame + 1)..<b.frame {
                let t = times[f - firstFrame]
                let speed = hypot(b.x - a.x, b.y - a.y) / Double(b.frame - a.frame)
                if let p = locate(f, near: guess(near, at: t), within: 2.5 + 0.2 * speed, speed: speed, sign: sign) { points.append(p) }
            }
        }
        points.sort { $0.frame < $1.frame }

        let known = points.count
        var missed = 0
        let patience = max(4, Int((0.3 * fps).rounded()))
        var f = points.last!.frame + 1
        while f - firstFrame < patches.count, missed <= patience {
            let t = times[f - firstFrame]
            let recent = points.filter { $0.time >= points.last!.time - 0.45 }
            guard recent.count >= 5 else { break }
            let speed = hypot(guess(recent, at: t).0 - guess(recent, at: t - 1 / fps).0, guess(recent, at: t).1 - guess(recent, at: t - 1 / fps).1)
            let gate = 2.5 + 0.25 * speed + 0.4 * Double(missed)
            if let p = locate(f, near: guess(recent, at: t), within: gate, speed: speed, sign: sign) { points.append(p); missed = 0 } else { missed += 1 }
            f += 1
        }
        // A few lucky specks after the ball is gone are not the ball.
        while points.count > known, points.suffix(6).last!.frame - points.suffix(6).first!.frame > 9 { points.removeLast() }
        return Track(points: points, score: track.score)
    }

    private func guess(_ p: [TrackPoint], at t: Double) -> (Double, Double) {
        (fit(p.count, at: t) { (p[$0].time, p[$0].x) }, fit(p.count, at: t) { (p[$0].time, p[$0].y) })
    }

    /// Whether the ball is brighter (1) or darker (-1) than what is behind it, or 0 if it changes.
    private func brightness(_ points: [TrackPoint]) -> Int {
        var up = 0, down = 0
        for p in points.suffix(20) where p.frame >= firstFrame && p.frame - firstFrame < patches.count {
            guard let back = background(p.frame, speed: 3) else { continue }
            let x = Int(p.x.rounded()) - x0, y = Int(p.y.rounded()) - y0
            guard x > 0, y > 0, x < width - 1, y < height - 1 else { continue }
            var strongest = 0
            for dy in -1...1 { for dx in -1...1 {
                let d = difference(p.frame, back, (y + dy) * width + x + dx)
                if abs(d) > abs(strongest) { strongest = d }
            } }
            if strongest > 0 { up += 1 } else if strongest < 0 { down += 1 }
        }
        return up > 4 * down ? 1 : down > 4 * up ? -1 : 0
    }

    /// Frames in which the ball was somewhere else.
    private func background(_ f: Int, speed: Double) -> [Int]? {
        let i = f - firstFrame
        let apart = min(max(1, Int((4 / max(speed, 0.05)).rounded(.up))), max(1, Int(0.3 * fps)))
        var list = [i - 2 * apart, i - apart, i + apart, i + 2 * apart].filter { $0 >= 0 && $0 < patches.count }
        var extra = 3
        while list.count < 3, extra < 8 {
            if i - extra * apart >= 0 { list.append(i - extra * apart) }
            extra += 1
        }
        return list.count >= 3 ? list : nil
    }

    private func difference(_ f: Int, _ back: [Int], _ pixel: Int) -> Int {
        let v = back.map { Int(patches[$0][pixel]) }.sorted()
        let middle = v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
        return Int(patches[f - firstFrame][pixel]) - middle
    }

    private func locate(_ f: Int, near p: (Double, Double), within gate: Double, speed: Double, sign: Int) -> TrackPoint? {
        guard p.0.isFinite, p.1.isFinite, let back = background(f, speed: speed) else { return nil }
        let reach = Int(gate.rounded(.up)) + 12
        let cx = Int(p.0.rounded()) - x0, cy = Int(p.1.rounded()) - y0
        guard cx - reach >= 0, cy - reach >= 0, cx + reach < width, cy + reach < height else { return nil }
        let side = 2 * reach + 1
        var d = [Double](repeating: 0, count: side * side)
        for y in 0..<side { for x in 0..<side {
            let v = difference(f, back, (cy + y - reach) * width + cx + x - reach)
            d[y * side + x] = Double(sign == 0 ? abs(v) : v * sign)
        } }
        var best = 0.0, at = (0, 0)
        var around: [Double] = []
        let fx = p.0 - Double(x0 + cx - reach), fy = p.1 - Double(y0 + cy - reach)
        for y in 1..<(side - 1) { for x in 1..<(side - 1) {
            let away = hypot(Double(x) - fx, Double(y) - fy)
            if away > gate + 4 { around.append(d[y * side + x]) } else if away <= gate, d[y * side + x] > best {
                best = d[y * side + x]; at = (x, y)
            }
        } }
        around.sort()
        guard best >= 7, best >= 1.6 * (around.isEmpty ? 0 : around[around.count * 99 / 100]) else { return nil }
        var sx = 0.0, sy = 0.0, sum = 0.0, area = 0.0
        for y in max(0, at.1 - 2)...min(side - 1, at.1 + 2) { for x in max(0, at.0 - 2)...min(side - 1, at.0 + 2) where d[y * side + x] >= 0.4 * best {
            let v = d[y * side + x]
            sx += v * Double(x); sy += v * Double(y); sum += v; area += 1
        } }
        return TrackPoint(frame: f, time: times[f - firstFrame], x: sx / sum + Double(x0 + cx - reach), y: sy / sum + Double(y0 + cy - reach),
                          radius: (area / .pi).squareRoot())
    }
}
