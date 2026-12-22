import Foundation

public struct FlightPoint: Codable {
    public var frame: Int
    public var time, x, y: Double
}

/// The ball lying still before it is hit, in pixels.
public struct Tee: Codable {
    public var x, y, diameter: Double
}

/// Works out the flight that best explains a tracked path, so the part the
/// camera could not see can be drawn. One camera cannot measure distance, so
/// typical golf shots and phone cameras fill in what the picture does not show.
public struct FlightFit {
    /// Values, in order: ball speed, launch angle, direction, spin, spin tilt,
    /// distance from camera to ball, sideways place, camera height, camera tilt,
    /// zoom and moment of impact.
    static let typical = [58.0, 15, 0, 4500, 0, 4.2, 0, 1.3, 3, 0.8, -0.03]
    static let spread = [12.0, 7, 8, 2000, 8, 1.2, 1, 0.3, 8, 0.35, 0.04]

    let values: [Double]
    /// How far each value may be from the typical one in this clip.
    private let spread: [Double]
    let width, height, start: Double
    /// Typical distance in pixels between the tracked path and the worked-out one.
    public let error: Double
    /// How unusual the shot and camera would have to be. Real shots stay below about 30.
    var oddness: Double { values.indices.reduce(0) { $0 + pow((values[$1] - Self.typical[$1]) / spread[$1], 2) } }
    /// Size of the first marks compared with a golf ball at the worked-out distance, and in pixels.
    /// In the test clips real balls start at 0.4 or more, and usually about 1.
    private(set) var startSize = 1.0, startRadius = 0.0
    private let count: Int
    /// Whether the path starts as big as a ball close by and fits a flight very exactly.
    /// In the test clips only real balls do.
    func isCertain(pictureSize: Double) -> Bool {
        let unit = pictureSize / 1920
        return startSize >= 0.2 && count >= 20 && startRadius >= 3.5 * unit && error <= 2 * unit
    }
    /// Whether a realistic golf shot could have made this path.
    /// Knowing where the ball lay leaves less freedom, so real shots then look a little odder.
    /// A certain path may be a very unusual shot, such as a low one that dives.
    func isRealistic(pictureSize: Double) -> Bool {
        // No ball is hit downwards, or looks five times too small.
        guard startSize >= 0.2, values[1] >= -5, error <= 10 * pictureSize / 1920 else { return false }
        return oddness <= (isCertain(pictureSize: pictureSize) ? 60 : usedTee ? 45 : 35)
    }
    private let offset: (x: Double, y: Double)
    private let last: Double
    private let usedTee: Bool

    /// `clipStart` is the time of the clip's first frame. A path that begins right there
    /// may have begun well after the hit.
    public init?(_ points: [TrackPoint], width: Int, height: Int, tee: Tee? = nil, clipStart: Double = -.infinity) {
        guard points.count >= 8, let first = points.first, let final = points.last else { return nil }
        var spread = Self.spread
        if first.time - clipStart < 0.3 { spread[10] = 0.3 }
        let w = Double(width), h = Double(height), t0 = first.time
        // The moving ball is blurred, so fast points are less exact than slow ones.
        let scale = points.indices.map { i -> Double in
            let a = points[max(0, i - 1)], b = points[min(points.count - 1, i + 1)]
            return max(w, h) / 1920 * 1.5 + 0.12 * hypot(b.x - a.x, b.y - a.y) / Double(max(1, b.frame - a.frame))
        }
        func misses(_ v: [Double]) -> [Double] {
            let seen = Self.picture(v, at: points.map { $0.time - t0 } + [v[10]], w, h)
            var r: [Double] = []
            r.reserveCapacity(points.count * 2 + v.count)
            for i in points.indices {
                r.append((seen[i].0 - points[i].x) / scale[i])
                r.append((seen[i].1 - points[i].y) / scale[i])
            }
            let rest = seen[points.count]
            if let tee {
                r.append((rest.0 - tee.x) / 6)
                r.append((rest.1 - tee.y) / 6)
                let across = 0.0427 * max(0.2, v[9]) * max(w, h) / max(1, v[5])
                r.append(log(across / tee.diameter) / 0.08)
            }
            for i in v.indices { r.append((v[i] - Self.typical[i]) / spread[i]) }
            return r
        }
        func soften(_ r: [Double]) -> ([Double], Double) {
            var weights = [Double](repeating: 1, count: r.count), cost = 0.0
            for i in points.indices {
                let e = r[2 * i] * r[2 * i] + r[2 * i + 1] * r[2 * i + 1]
                weights[2 * i] = 1 / (1 + e / 9); weights[2 * i + 1] = weights[2 * i]
                cost += 9 * log(1 + e / 9)
            }
            for i in (2 * points.count)..<r.count { cost += r[i] * r[i] }
            return (weights, cost)
        }
        var best = Self.typical, bestCost = Double.infinity
        for speed in [45.0, 65] { for launch in [8.0, 18] { for tilt in [-3.0, 6] {
            var v = Self.typical
            v[0] = speed; v[1] = launch; v[8] = tilt
            v[2] = atan((points[points.count / 2].x - w / 2) / (Self.typical[9] * max(w, h))) * 180 / .pi
            var r = misses(v), (weights, cost) = soften(r), damping = 1e-2
            for _ in 0..<60 {
                let columns = v.indices.map { j -> [Double] in
                    var moved = v
                    let step = spread[j] * 1e-3
                    moved[j] += step
                    return zip(misses(moved), r).map { ($0 - $1) / step }
                }
                var a = v.indices.map { i in v.indices.map { j in
                    var s = 0.0
                    for k in r.indices { s += weights[k] * columns[i][k] * columns[j][k] }
                    return s
                } }
                let g = v.indices.map { i in -r.indices.reduce(0) { $0 + weights[$1] * columns[i][$1] * r[$1] } }
                for i in v.indices { a[i][i] *= 1 + damping }
                guard let step = solve(a, g) else { break }
                let next = zip(v, step).map(+), nextR = misses(next), (nextW, nextCost) = soften(nextR)
                if nextCost < cost {
                    let gain = cost - nextCost
                    v = next; r = nextR; weights = nextW; cost = nextCost; damping = max(1e-7, damping / 5)
                    if gain < 1e-4 * cost { break }
                } else { damping *= 6; if damping > 1e7 { break } }
            }
            if cost < bestCost { best = v; bestCost = cost }
        } } }
        guard bestCost.isFinite else { return nil }
        let seen = Self.picture(best, at: points.map { $0.time - t0 }, w, h)
        error = points.indices.map { hypot(seen[$0].0 - points[$0].x, seen[$0].1 - points[$0].y) }.sorted()[points.count / 2]
        let tail = points.indices.suffix(4)
        offset = (tail.reduce(0) { $0 + points[$1].x - seen[$1].0 } / Double(tail.count),
                  tail.reduce(0) { $0 + points[$1].y - seen[$1].1 } / Double(tail.count))
        values = best; self.spread = spread; self.width = w; self.height = h; start = t0; last = final.time; usedTee = tee != nil; count = points.count
        let early = points.prefix(6), depths = depth(at: early.map(\.time))
        startRadius = early.map(\.radius).sorted()[early.count / 2]
        startSize = zip(early, depths).map { $0.radius / (0.02135 * focal / $1) }.sorted()[early.count / 2]
    }

    /// When the ball meets the ground. `edge` is how far down the picture the far
    /// edge of the grass is at a place across it. The ground is taken to rise or
    /// fall evenly from the ball's first place to that edge; without it, as flat.
    func landing(edge: (Double) -> Double?) -> Double {
        let tilt = values[8] * .pi / 180
        var end = 0.0, slope = 0.0
        Self.fly(values, until: 15) { t, p in
            end = t
            guard t >= 0.2 else { return true }
            let u = width / 2 + focal * p.x / max(0.2, p.z * cos(tilt) + (p.y - values[7]) * sin(tilt))
            if let v = edge(u) { slope = tan(rise(to: v)) }
            return p.y > slope * (p.z - values[5])
        }
        return start + values[10] + end
    }

    /// How far the ball is in front of the camera, in metres.
    private func depth(at times: [Double]) -> [Double] {
        let tilt = values[8] * .pi / 180, flown = times.map { $0 - start - values[10] }
        var path: [Double] = []
        Self.fly(values, until: max(0.02, flown.max() ?? 0)) { _, p in
            path.append(max(0.2, p.z * cos(tilt) + (p.y - values[7]) * sin(tilt)))
            return true
        }
        return flown.map { path[min(path.count - 1, max(0, Int($0 / 0.01)))] }
    }

    private var focal: Double { max(0.2, values[9]) * max(width, height) }

    /// How steeply the ground would climb, in radians, if its far edge is this far down the picture.
    private func rise(to y: Double) -> Double { values[8] * .pi / 180 + atan((height / 2 - y) / focal) }

    /// Leaves out an edge that no golf course has. If the ground seems to climb
    /// more than 7 degrees, it was the top of trees or a hill behind the grass.
    func believable(_ edge: @escaping (Double) -> Double?) -> (Double) -> Double? {
        { x in edge(x).flatMap { (-3.0...7.0).contains(self.rise(to: $0) * 180 / .pi) ? $0 : nil } }
    }

    /// Where the ball is in the picture. Joins up with the end of the tracked path.
    public func place(at times: [Double]) -> [(x: Double, y: Double)] {
        zip(times, Self.picture(values, at: times.map { $0 - start }, width, height)).map { t, p in
            let fade = exp(-max(0, t - last) / 0.7)
            return (p.0 + offset.x * fade, p.1 + offset.y * fade)
        }
    }

    /// The flight for `track`, or nil if no realistic golf shot explains it.
    static func best(for track: Track, tee: Tee?, width: Int, height: Int, clipStart: Double = -.infinity) -> FlightFit? {
        let size = Double(max(width, height))
        func attempt(_ tee: Tee?) -> FlightFit? {
            FlightFit(track.points, width: width, height: height, tee: tee, clipStart: clipStart).flatMap {
                $0.error <= 5 * size / 1920 && $0.isRealistic(pictureSize: size) ? $0 : nil
            }
        }
        let plain = attempt(nil), placed = tee.flatMap(attempt)
        // If the spot on the ground makes the path fit much worse, it was not the ball.
        let trusted = placed.flatMap { p in p.error <= (plain?.error ?? 5) * 1.5 + 1 ? p : nil }
        return trusted ?? plain
    }

    /// One place per frame from the end of `track` until the ball lands.
    func rest(of track: Track, fps: Double, edge: (Double) -> Double? = { _ in nil }) -> [FlightPoint] {
        let count = Int((landing(edge: edge) - track.last.time) * fps)
        guard count > 0 else { return [] }
        let times = (1...count).map { track.last.time + Double($0) / fps }
        return zip(times, place(at: times)).enumerated().map {
            FlightPoint(frame: track.last.frame + 1 + $0.offset, time: $0.element.0, x: $0.element.1.x, y: $0.element.1.y)
        }
    }

    /// The first marks can be on the club. Drops those that the flight rules out.
    func withoutClubMarks(_ track: Track) -> Track {
        let p = track.points, unit = max(width, height) / 1920
        let seen = Self.picture(values, at: p.map { $0.time - start }, width, height)
        let off = p.indices.prefix(5).last { i in
            if p[i].time <= start + values[10] { return true }
            let step = hypot(p[i + 1].x - p[i].x, p[i + 1].y - p[i].y) / Double(p[i + 1].frame - p[i].frame)
            return hypot(seen[i].0 - p[i].x, seen[i].1 - p[i].y) > max(20 * unit, 0.3 * step)
        }
        guard let off, p.count - off - 1 >= 6 else { return track }
        var cut = track
        cut.points = Array(p[(off + 1)...])
        return cut
    }

    /// When and where the ball was hit.
    func strike(tee: Tee?) -> (time: Double, x: Double, y: Double) {
        let p = Self.picture(values, at: [values[10]], width, height)[0]
        return (start + values[10], usedTee ? tee?.x ?? p.0 : p.0, usedTee ? tee?.y ?? p.1 : p.1)
    }

    /// Gravity, air drag and lift from spin, with published wind-tunnel
    /// coefficients for golf balls (Smits and Smith, 1994).
    private static func fly(_ v: [Double], until: Double, _ visit: (Double, SIMD3<Double>) -> Bool) {
        let dt = 0.01
        let up = v[1] * .pi / 180, side = v[2] * .pi / 180, tilt = v[4] * .pi / 180
        var p = SIMD3(v[6], 0.02, max(1, v[5]))
        var s = SIMD3(sin(side) * cos(up), sin(up), cos(side) * cos(up)) * max(5, v[0])
        let spin = max(0, v[3]) * 2 * .pi / 60
        func pull(_ s: SIMD3<Double>, _ t: Double) -> SIMD3<Double> {
            let fast = max(0.1, (s * s).sum().squareRoot()), flat = max(0.1, hypot(s.x, s.z))
            let ratio = spin * exp(-t / 25) * 0.02135 / fast
            let k = 0.5 * 1.2 * 0.001432 / 0.0459 * fast
            let lift = SIMD3(-s.x * s.y, flat * flat, -s.z * s.y) / (fast * flat)
            let across = SIMD3(s.z, 0, -s.x) / flat
            var f = s * (-k * (0.24 + 0.18 * ratio))
            f += (lift * cos(tilt) + across * sin(tilt)) * (k * fast * 0.54 * pow(max(ratio, 1e-6), 0.4))
            f.y -= 9.81
            return f
        }
        var t = 0.0
        while t <= until + dt {
            guard visit(t, p) else { return }
            let a = pull(s, t), middle = s + a * (dt / 2)
            p += middle * dt
            s += pull(middle, t + dt / 2) * dt
            t += dt
        }
    }

    private static func picture(_ v: [Double], at times: [Double], _ w: Double, _ h: Double) -> [(Double, Double)] {
        let focal = max(0.2, v[9]) * max(w, h), tilt = v[8] * .pi / 180
        var path: [(Double, Double)] = []
        fly(v, until: max(0.02, (times.max() ?? 0) - v[10])) { _, p in
            let y = p.y - v[7]
            let depth = max(0.2, p.z * cos(tilt) + y * sin(tilt))
            path.append((w / 2 + focal * p.x / depth, h / 2 - focal * (y * cos(tilt) - p.z * sin(tilt)) / depth))
            return true
        }
        return times.map { t in
            let at = max(0, (t - v[10]) / 0.01), i = min(Int(at), path.count - 2), part = min(1, at - Double(i))
            return (path[i].0 + part * (path[i + 1].0 - path[i].0), path[i].1 + part * (path[i + 1].1 - path[i].1))
        }
    }
}

private func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
    let n = b.count
    var m = zip(a, b).map { $0 + [$1] }
    for i in 0..<n {
        let pivot = (i..<n).max { abs(m[$0][i]) < abs(m[$1][i]) }!
        m.swapAt(i, pivot)
        guard abs(m[i][i]) > 1e-14 else { return nil }
        for r in 0..<n where r != i {
            let k = m[r][i] / m[i][i]
            if k != 0 { for c in i...n { m[r][c] -= k * m[i][c] } }
        }
    }
    let x = (0..<n).map { m[$0][n] / m[$0][$0] }
    return x.allSatisfy(\.isFinite) ? x : nil
}
