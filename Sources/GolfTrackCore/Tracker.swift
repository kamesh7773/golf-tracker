import Foundation

public struct Candidate {
    public var x, y, area: Double
    public init(x: Double, y: Double, area: Double) { self.x = x; self.y = y; self.area = area }
}

public struct TrackPoint: Codable, Equatable {
    public var frame: Int
    public var time: Double
    public var x, y, radius: Double
}

public struct Track: Codable {
    public init(points: [TrackPoint], score: Double) { self.points = points; self.score = score }
    public var points: [TrackPoint]
    public var score: Double
    /// False when no realistic golf shot could have made this path.
    public var realistic = true
    public var first: TrackPoint { points.first! }
    public var last: TrackPoint { points.last! }
    /// The same path with all times multiplied by `factor`.
    func timed(_ factor: Double) -> Track {
        var copy = self
        for i in points.indices { copy.points[i].time *= factor }
        return copy
    }
    public var missedInside: Int { last.frame - first.frame + 1 - points.count }

    /// The part up to the highest place in the picture. On the way down a ball
    /// speeds up on screen again, so its shape is judged on this part only.
    var rising: [TrackPoint] {
        let top = points.indices.min { points[$0].y < points[$1].y }!
        return top >= 5 ? Array(points[...top]) : points
    }
    /// How many times faster it moves on screen at the start than at the end of its rise.
    /// Uses typical speeds, so one stray jump cannot make a bird look like a ball.
    public var slowing: Double {
        func pace(_ q: ArraySlice<TrackPoint>) -> Double {
            zip(q, q.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) / max($1.time - $0.time, 1e-6) }.sorted()[(q.count - 1) / 2]
        }
        let p = rising, third = max(2, p.count / 3)
        return pace(p.prefix(third)) / max(pace(p.suffix(third)), 4)
    }
    /// Size at the end of the rise compared with the start.
    public var growth: Double {
        let p = rising, third = max(2, p.count / 3)
        return p.suffix(third).map(\.radius).reduce(0, +) / max(p.prefix(third).map(\.radius).reduce(0, +), 1e-9)
    }
    /// Whether it starts by going up the picture, as every struck ball does from behind.
    public var startsUpward: Bool {
        let p = rising, a = p[0], b = p[max(1, p.count / 3)]
        return a.y - b.y > 0.5 * abs(b.x - a.x)
    }
    /// Filmed from behind, a ball flying away slows down on screen and does not grow.
    public var looksLikeBall: Bool { realistic && startsUpward && slowing >= 2.5 && growth <= 1.15 }
}

/// Finds candidates near a place without checking every one in the frame.
struct Grid {
    private let cell: Double
    private let columns, rows: Int
    private var cells: [[Int]]
    init(_ list: [Candidate], cell: Double) {
        self.cell = cell
        columns = Int((list.map(\.x).max() ?? 0) / cell) + 1
        rows = Int((list.map(\.y).max() ?? 0) / cell) + 1
        cells = [[Int]](repeating: [], count: columns * rows)
        for (i, c) in list.enumerated() { cells[Int(c.y / cell) * columns + Int(c.x / cell)].append(i) }
    }
    /// Visits everything within one cell size of the place, plus some extras.
    @inline(__always)
    func near(_ x: Double, _ y: Double, _ visit: (Int) -> Void) {
        guard abs(x) < 1e5, abs(y) < 1e5 else { return }
        let cx = Int((x / cell).rounded(.down)), cy = Int((y / cell).rounded(.down))
        for row in max(0, cy - 1)..<max(0, cy - 1, min(rows, cy + 2)) {
            for column in max(0, cx - 1)..<max(0, cx - 1, min(columns, cx + 2)) {
                for i in cells[row * columns + column] { visit(i) }
            }
        }
    }
}

/// Links single-frame candidates into smooth paths that could be a ball.
public struct TrackBuilder {
    public var width: Double
    public var fps: Double
    public var minPoints = 6
    public init(width: Double, fps: Double) { self.width = width; self.fps = fps }

    /// `progress` is called for every frame, with how much is done from 0 to 1. If it throws, the work stops.
    public func build(_ frames: [[Candidate]], times: [Double], progress: (Double) throws -> Void = { _ in }) throws -> [Track] {
        let maxStep = width * 0.12
        let minStep = max(1.0, width / 1920)
        let maxGap = max(2, Int((0.05 * fps).rounded())), longGap = max(4, Int((0.15 * fps).rounded()))
        var used = Set<Int>()
        func key(_ f: Int, _ c: Int) -> Int { f << 12 | c }
        var found: [(Track, [Int])] = []
        guard frames.count > 2 else { return [] }
        let cell = maxStep
        let grids = frames.map { Grid($0, cell: cell) }
        /// How many spots at least this big there are per pixel around each spot.
        let density = zip(frames, grids).map { list, grid in
            list.map { c -> Double in
                var count = 0
                grid.near(c.x, c.y) { if list[$0].area >= 0.7 * c.area { count += 1 } }
                return Double(count) / (9 * cell * cell)
            }
        }

        var next: [Int] = [], recent: [(Double, Candidate)] = []
        for f in 0..<(frames.count - 2) {
            try progress(Double(f) / Double(frames.count))
            for (ai, a) in frames[f].enumerated() where !used.contains(key(f, ai)) {
                next.removeAll(keepingCapacity: true)
                grids[f + 1].near(a.x, a.y) { next.append($0) }
                for bi in next where !used.contains(key(f + 1, bi)) {
                    let b = frames[f + 1][bi]
                    let step = hypot(b.x - a.x, b.y - a.y)
                    guard step >= minStep, step <= maxStep, similar(a, b) else { continue }
                    var members = [(f, ai), (f + 1, bi)]
                    // How hard the path is to explain by random specks or a still object.
                    var missed = 0, surprise = 0.0
                    var g = f + 2
                    while g < frames.count, missed <= min(longGap, max(maxGap, members.count / 2)) {
                        recent.removeAll(keepingCapacity: true)
                        for m in members.suffix(5) { recent.append((times[m.0], frames[m.0][m.1])) }
                        let (straight, curved) = predict(recent, at: times[g]), latest = recent.last!.1
                        let lastStep = speed(recent) * (times[g] - recent.last!.0)
                        let gate = 3 + (members.count < 4 ? 0.45 : 0.3) * lastStep
                        var best = -1, bestDistance = gate
                        func look(_ px: Double, _ py: Double) {
                            grids[g].near(px, py) { ci in
                                let c = frames[g][ci]
                                guard similar(latest, c) else { return }
                                let d = hypot(c.x - px, c.y - py)
                                if d < bestDistance { best = ci; bestDistance = d }
                            }
                        }
                        look(straight.0, straight.1)
                        if let curved { look(curved.0, curved.1) }
                        if best >= 0 {
                            let c = frames[g][best], from = latest
                            let byChance = -log(density[g][best] * .pi * (bestDistance * bestDistance + 2))
                            let byStandingStill = log(1 + (pow(c.x - from.x, 2) + pow(c.y - from.y, 2)) / 2)
                            surprise += max(0, min(byChance, byStandingStill))
                            members.append((g, best)); missed = 0
                        }
                        else if members.count < 4 { break }
                        else { missed += 1 }
                        g += 1
                    }
                    guard members.count >= minPoints else { continue }
                    let points = members.map { m -> TrackPoint in
                        let c = frames[m.0][m.1]
                        return TrackPoint(frame: m.0, time: times[m.0], x: c.x, y: c.y, radius: (c.area / .pi).squareRoot())
                    }
                    let score = Self.score(points, width: width) * surprise / Double(members.count)
                    guard score > 0 else { continue }
                    let ids = members.map { key($0.0, $0.1) }
                    found.append((Track(points: points, score: score), ids))
                    if members.count >= 12 { used.formUnion(ids) }
                }
            }
        }
        found.sort { $0.0.score > $1.0.score }
        var taken = Set<Int>()
        var result: [Track] = []
        for (track, ids) in found where result.count < 5 {
            if ids.filter(taken.contains).count * 3 > ids.count { continue }
            taken.formUnion(ids)
            result.append(track)
        }
        return result
    }

    private func similar(_ a: Candidate, _ b: Candidate) -> Bool {
        let ratio = (a.area + 4) / (b.area + 4)
        return ratio < 4 && ratio > 0.25
    }

    private func speed(_ p: [(Double, Candidate)], before end: Int = 0) -> Double {
        let a = p[p.count - 2 - end], b = p[p.count - 1 - end]
        return hypot(b.1.x - a.1.x, b.1.y - a.1.y) / max(b.0 - a.0, 1e-6)
    }

    /// Where the path could be next. One guess keeps slowing down at the same rate,
    /// as a ball flying away does; the other follows a curve, for when it drops.
    private func predict(_ p: [(Double, Candidate)], at t: Double) -> (straight: (Double, Double), curved: (Double, Double)?) {
        let last = p[p.count - 1], before = p[p.count - 2]
        let frame = 1 / fps
        var slowdown = 0.8
        if p.count > 2 {
            let apart = (last.0 - p[p.count - 3].0) / 2 / frame
            slowdown = pow(speed(p) / max(speed(p, before: 1), 1e-6), 1 / max(apart, 0.5))
            slowdown = min(1.1, max(0.4, slowdown))
        }
        var share = 0.0, step = 1.0
        for _ in 0..<max(1, Int(((t - last.0) / frame).rounded())) { step *= slowdown; share += step }
        let k = share * frame / max(last.0 - before.0, 1e-6)
        return ((last.1.x + k * (last.1.x - before.1.x), last.1.y + k * (last.1.y - before.1.y)),
                p.count < 4 ? nil : (fit(p.count, at: t) { (p[$0].0, p[$0].1.x) }, fit(p.count, at: t) { (p[$0].0, p[$0].1.y) }))
    }

    /// Longer, smoother paths that travel somewhere score higher. Seen from behind,
    /// a ball flying away also shrinks and slows down on screen; birds do not.
    public static func score(_ p: [TrackPoint], width: Double) -> Double {
        let xs = p.map(\.x), ys = p.map(\.y)
        let extent = hypot(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        guard extent > width * 0.05 else { return 0 }
        var turning = 0.0, rough = 0.0, path = 0.0
        for i in 1..<p.count { path += hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]) }
        let mean = path / Double(p.count - 1)
        for i in 1..<(p.count - 1) {
            let ax = xs[i] - xs[i - 1], ay = ys[i] - ys[i - 1]
            let bx = xs[i + 1] - xs[i], by = ys[i + 1] - ys[i]
            if hypot(ax, ay) > 3, hypot(bx, by) > 3 {
                turning += abs(atan2(ax * by - ay * bx, ax * bx + ay * by))
            }
            rough += hypot(bx - ax, by - ay)
        }
        rough /= Double(p.count - 2) * (mean + 1.5)
        let track = Track(points: p, score: 0)
        let shrink = track.growth <= 1.15 ? 1.25 : max(0.3, 1.15 / track.growth)
        let straight = 1 / (1 + max(0, turning - 1.0))
        let leaving = min(4, max(0.2, track.slowing / 1.5)) * (track.startsUpward ? 1 : 0.2)
        let filled = Double(p.count) / Double(p.last!.frame - p.first!.frame + 1)
        return Double(p.count) * filled * leaving * shrink * straight / (1 + 2 * rough)
    }
}

/// Least-squares curve (a parabola) through `count` samples of (x, y), evaluated at `x`.
/// Called millions of times on a long clip, so it takes no memory from the heap.
@inline(__always)
func fit(_ count: Int, at x: Double, _ sample: (Int) -> (Double, Double)) -> Double {
    let origin = sample(count - 1).0, scale = max(origin - sample(0).0, 1e-9)
    var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0, s4 = 0.0, r = SIMD3<Double>()
    for i in 0..<count {
        let (xi, yi) = sample(i), u = (xi - origin) / scale, u2 = u * u
        s0 += 1; s1 += u; s2 += u2; s3 += u2 * u; s4 += u2 * u2
        r += SIMD3(1, u, u2) * yi
    }
    // The inverse of the symmetric matrix [s0 s1 s2; s1 s2 s3; s2 s3 s4].
    let a = s2 * s4 - s3 * s3, b = s2 * s3 - s1 * s4, c = s1 * s3 - s2 * s2
    let d = s0 * s4 - s2 * s2, e = s1 * s2 - s0 * s3, f = s0 * s2 - s1 * s1
    let size = s0 * a + s1 * b + s2 * c
    guard abs(size) > 1e-12 else { return sample(count - 1).1 }
    let at = (x - origin) / scale
    let v = SIMD3((SIMD3(a, b, c) * r).sum(), (SIMD3(b, d, e) * r).sum(), (SIMD3(c, e, f) * r).sum()) / size
    return v.x + at * (v.y + at * v.z)
}
