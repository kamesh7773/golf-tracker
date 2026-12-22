import AVFoundation

public struct AnalyzeOptions {
    public var region = Region()
    public var start: Double?
    public var end: Double?
    public var video = true
    /// Also try Apple's detector, to compare.
    public var apple = true
    /// Called now and then with how much is done, from 0 to 1.
    public var progress: (@Sendable (Double) -> Void)?
    public init() {}
}

public struct MethodResult: Codable {
    public var name: String
    public var tracks: [Track]
    /// Shorter paths are ignored: parts of a club swing can look like a ball briefly.
    public var minSeconds: Double
    /// Which path the flight was worked out for.
    public var chosen: Int?
    public var best: Track? { chosen.map { tracks[$0] } ?? tracks.first { $0.looksLikeBall && $0.last.time - $0.first.time >= minSeconds } }
}

public struct ClipReport: Codable {
    public var clip: String
    public var width, height, frames: Int
    public var fps: Double
    public var apple, comparison: MethodResult
    /// The moment the ball was hit, and where it lay.
    public var strike: FlightPoint?
    /// Where the ball should be after frame comparison lost it. Calculated, not seen.
    public var calculated: [FlightPoint]
    /// How far down the picture the grass ends where the ball lands, if that could be seen.
    public var grassEnds: Double?
    /// How many times slower than real life the clip plays: 1, or 2, 4 or 8 for slow motion.
    public var slow: Int
    /// The ball on the ground before the shot, if it was found.
    public var tee: Tee?
    /// Frames Apple's detector returned an error for.
    public var appleRefused: [Int]
    public var methods: [MethodResult] { [apple, comparison] }
}

/// Finds the ball in a clip. Stops with `CancellationError` if the task is cancelled.
public func findShot(in clip: ClipInfo, _ o: AnalyzeOptions) throws -> ClipReport {
    let diff = FrameDiff(width: clip.width, height: clip.height, fps: clip.fps, region: o.region)
    let apple = o.apple ? AppleTrajectories(width: clip.width, height: clip.height, region: o.region, length: 5) : nil
    let from = o.start ?? 0, length = max(0.1, min(o.end ?? clip.duration, clip.duration) - from)
    func report(_ time: CMTime, _ base: Double, _ share: Double) throws {
        try Task.checkCancellation()
        o.progress?(base + share * min(1, max(0, (time.seconds - from) / length)))
    }
    var times: [Double] = []
    try forEachFrame(of: clip, from: o.start, to: o.end) { index, time, buffer in
        try report(time, 0, 0.5)
        times.append(time.seconds)
        diff.add(buffer)
        try apple?.add(buffer, index: index, time: time)
    }
    guard times.count > 5 else { throw ToolError("\(clip.url.lastPathComponent) is too short to check.") }
    let builder = TrackBuilder(width: Double(max(clip.width, clip.height)), fps: clip.fps)
    var comparison = MethodResult(name: "Frame comparison", tracks: try builder.build(diff.frames, times: times) {
        try Task.checkCancellation()
        o.progress?(0.5 + 0.2 * $0)
    }, minSeconds: 0.25)
    /// How odd the shot would be, or nil if no golf shot could have made this path.
    func oddness(_ track: Track, slow: Int) -> Double? {
        realFlight(track, slow: slow)?.oddness
    }
    func realFlight(_ track: Track, slow: Int) -> FlightFit? {
        FlightFit(track.timed(1 / Double(slow)).points, width: clip.width, height: clip.height, clipStart: times[0] / Double(slow))
            .flatMap { $0.isRealistic(pictureSize: builder.width) ? $0 : nil }
    }
    let likely = comparison.best
    var certain: [Track] = []
    for i in comparison.tracks.indices where comparison.tracks[i].looksLikeBall && comparison.tracks[i].points.count >= 8 {
        let fit = realFlight(comparison.tracks[i], slow: 1)
        comparison.tracks[i].realistic = fit != nil
        if fit?.isCertain(pictureSize: builder.width) == true { certain.append(comparison.tracks[i]) }
    }
    /// How much slower than real life the clip must play for `track` to be a golf shot.
    /// Only a very clear path (balls in the test clips score over 220, other things under 110) says that much.
    func slowMotion(_ track: Track) -> Int? {
        guard track.score >= 150 else { return nil }
        return [2, 4, 8].compactMap { s in oddness(track, slow: s).map { (slow: s, oddness: $0) } }.min { $0.oddness < $1.oddness }?.slow
    }
    var slow = 1, tried = Set<Int>()
    if let likely, let place = comparison.tracks.firstIndex(where: { $0.points == likely.points }),
       !comparison.tracks[place].realistic, let found = slowMotion(likely) {
        slow = found
        certain = []
        for i in comparison.tracks.indices { comparison.tracks[i].realistic = i == place }
    }
    // Certain paths are tried first, whatever their score.
    comparison.tracks = certain + comparison.tracks.filter { t in !certain.contains { $0.points == t.points } }
    var tee: Tee?, strike: FlightPoint?, calculated: [FlightPoint] = [], grassEnds: Double?
    // Usually runs once. A path that no golf shot explains is dropped and the next one is tried.
    while let best = comparison.best, let place = comparison.tracks.firstIndex(where: { $0.points == best.points }) {
        let toReal = 1 / Double(slow), toClip = Double(slow)
        var follower = Follower(track: best, clipWidth: clip.width, clipHeight: clip.height, fps: clip.fps)
        var finder = TeeFinder(track: best.timed(toReal), clipWidth: clip.width, clipHeight: clip.height)
        var ground = GroundEdge()
        let looks = Set((0..<9).map { (times.count - 1) * $0 / 8 })
        try forEachFrame(of: clip, from: o.start, to: o.end) { index, time, buffer in
            try report(time, 0.7, 0.3)
            follower.add(buffer, index: index, time: time.seconds)
            finder.add(buffer, time: time.seconds * toReal)
            if looks.contains(index) { ground.add(buffer) }
        }
        var track = follower.follow(best).timed(toReal)
        tee = finder.find()
        if let fit = FlightFit.best(for: track, tee: tee, width: clip.width, height: clip.height, clipStart: times[0] * toReal) {
            track = fit.withoutClubMarks(track)
            let edge = fit.believable(ground.edge(at:))
            calculated = fit.rest(of: track, fps: clip.fps * toClip, edge: edge)
            grassEnds = edge(calculated.last?.x ?? track.last.x)
            var hit = fit.strike(tee: tee)
            hit.time *= toClip
            track = track.timed(toClip)
            calculated = slow == 1 ? calculated : playable(calculated, slow: slow, times: times, fps: clip.fps)
            // A hit from before the clip began was not seen, and its place is only a loose guess.
            if hit.time >= times[0], hit.time < track.first.time {
                strike = FlightPoint(frame: times.lastIndex { $0 <= hit.time } ?? 0, time: hit.time, x: hit.x, y: hit.y)
            }
            comparison.tracks[place] = track
            comparison.chosen = place
            break
        }
        tee = nil
        // The whole flight can show a different speed than its first part did.
        tried.insert(slow)
        if let found = slowMotion(track.timed(toClip)), !tried.contains(found) { slow = found; continue }
        comparison.tracks[place].realistic = false
    }
    return ClipReport(
        clip: clip.url.lastPathComponent, width: clip.width, height: clip.height, frames: times.count, fps: clip.fps,
        apple: MethodResult(name: "Apple", tracks: Array(apple?.tracks().prefix(5) ?? []), minSeconds: 0),
        comparison: comparison, strike: strike, calculated: calculated, grassEnds: grassEnds, slow: slow, tee: tee, appleRefused: apple?.refused ?? [])
}

/// Puts calculated places back on the clip's own clock. After the clip's last frame
/// they run at real speed, so a slow-motion clip does not end in a long still picture.
/// Goes by time, because frames are not evenly spaced if only part of the clip is slowed.
func playable(_ points: [FlightPoint], slow: Int, times: [Double], fps: Double) -> [FlightPoint] {
    let end = times.last!, lastFrame = times.count - 1
    return points.map { point in
        var p = point
        p.time *= Double(slow)
        if p.time <= end {
            p.frame = times.lastIndex { $0 <= p.time } ?? 0
        } else {
            p.time = end + (p.time - end) / Double(slow)
            p.frame = lastFrame + max(1, Int(((p.time - end) * fps).rounded(.up)))
        }
        return p
    }
}

/// Checks a clip and saves the numbers and a marked video.
public func analyze(_ url: URL, out: URL, _ o: AnalyzeOptions) async throws -> ClipReport {
    let clip = try await openClip(url)
    let report = try findShot(in: clip, o)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(report).write(to: out.appendingPathComponent("report.json"))
    if o.video {
        try await render(clip, report, to: out.appendingPathComponent("marked.mov"), o)
        if report.comparison.best != nil, o.start == nil, o.end == nil {
            try await drawTracer(on: clip, report, to: out.appendingPathComponent("tracer.mov"))
        }
    }
    return report
}

public func summary(_ r: ClipReport) -> String {
    func row(_ label: String, _ value: (Track) -> String) -> String {
        label.padding(toLength: 24, withPad: " ", startingAt: 0)
            + r.methods.map { ($0.best.map(value) ?? "-").padding(toLength: 22, withPad: " ", startingAt: 0) }.joined()
    }
    func place(_ p: TrackPoint) -> String {
        let x = p.x / Double(r.width), y = p.y / Double(r.height)
        return (y < 0.33 ? "top" : y < 0.67 ? "middle" : "bottom") + " " + (x < 0.33 ? "left" : x < 0.67 ? "centre" : "right")
    }
    let unsure = r.methods.filter { $0.best == nil && !$0.tracks.isEmpty }.map {
        "\n\($0.name) saw something moving, but it did not move like a ball flying away."
    }.joined()
    let top = r.comparison.best.map { b in b.points.indices.min { b.points[$0].y < b.points[$1].y }! }
    let down = r.comparison.best.map { b in b.points.count - 1 - top! } ?? 0
    let flight = r.comparison.best == nil ? "" : (r.slow > 1 ? "\nThis is slow motion: it plays about \(r.slow) times slower than real life." : "") + "\nSeen on the way down: \(down) frames. "
        + (r.calculated.last.map { String(format: "Calculated after that: %.1f s, until it lands at about %.1f s.", $0.time - r.comparison.best!.last.time, $0.time) }
            ?? "The rest of the flight could not be calculated.")
        + (r.tee.map { String(format: "\nBall on the ground before the shot: %.0f, %.0f, %.0f pixels wide.", $0.x, $0.y, $0.diameter) }
            ?? "\nThe ball on the ground was not found, so the landing place is less certain.")
        + (r.grassEnds.map { String(format: "\nThe grass ends at %.0f, the ball lands at %.0f (pixels from the top).", $0, r.calculated.last?.y ?? 0) }
            ?? "\nThe end of the grass was not found, so the landing place is less certain.")
    return """
    \(r.clip)  (\(r.width)x\(r.height), \(String(format: "%.0f", r.fps)) fps, \(r.frames) frames)
    \(row("") { _ in "" }.prefix(24))\(r.methods.map { $0.name.padding(toLength: 22, withPad: " ", startingAt: 0) }.joined())
    \(row("Frames with a ball") { "\($0.points.count)" })
    \(row("First seen") { String(format: "%.2f s (frame %d)", $0.first.time, $0.first.frame) })
    \(row("Lost after") { String(format: "%.2f s (frame %d)", $0.last.time, $0.last.frame) })
    \(row("Lost where in picture") { place($0.last) })
    \(row("Frames missed between") { "\($0.missedInside)" })\(flight)\(unsure)\(r.appleRefused.isEmpty ? "" : "\nApple's detector gave an error on \(r.appleRefused.count) of \(r.frames) frames.")
    """
}

/// The known answer for the frame shown at `time`.
private func nearest(_ truth: [TruthPoint], _ time: Double) -> TruthPoint? {
    truth.min { abs($0.time - time) < abs($1.time - time) }.flatMap { abs($0.time - time) < 0.002 ? $0 : nil }
}

/// How far the calculated part is from the known answer of a synthetic clip.
public func checkCalculated(_ r: ClipReport, against truth: [TruthPoint]) -> String? {
    let off = r.calculated.compactMap { p in nearest(truth, p.time).map { hypot(p.x - $0.x, p.y - $0.y) } }
    guard let last = off.last else { return nil }
    return String(format: "Calculated part: typically %.0f pixels off, %.0f at the end (%d frames)", off.sorted()[off.count / 2], last, off.count)
}

/// Compares a method's best path with the known answer of a synthetic clip.
public func check(_ m: MethodResult, against truth: [TruthPoint]) -> String {
    func ballFrames(_ track: Track) -> Set<Int> {
        Set(track.points.compactMap { p in
            nearest(truth, p.time).flatMap { hypot(p.x - $0.x, p.y - $0.y) <= max(5, 1.5 * $0.radius) ? $0.frame : nil }
        })
    }
    let hit = m.best.map(ballFrames) ?? []
    let anywhere = m.tracks.reduce(into: Set<Int>()) { $0.formUnion(ballFrames($1)) }
    let total = m.best?.points.count ?? 0
    let bands = [(0.0, 15.0), (15, 30), (30, 60), (60, 100), (100, 400)].map { low, high -> String in
        let inBand = truth.filter { $0.distance >= low && $0.distance < high }
        return "\(Int(low))-\(Int(high))m \(inBand.filter { hit.contains($0.frame) }.count)/\(inBand.count)"
    }
    return "\(m.name): \(hit.count) of \(total) marked frames are really the ball (\(anywhere.count) in all paths) | " + bands.joined(separator: "  ")
}
