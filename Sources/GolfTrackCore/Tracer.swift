import AVFoundation
import VideoToolbox

/// The line to draw: from where the ball lay, through every place it was seen,
/// then the calculated part until it lands.
struct TracerPath {
    var seen: [FlightPoint] = [], calculated: [FlightPoint] = []
    var landing: FlightPoint? { calculated.last }

    init?(_ r: ClipReport) {
        guard let best = r.comparison.best else { return nil }
        seen = (r.strike.map { [$0] } ?? []) + best.points.map { FlightPoint(frame: $0.frame, time: $0.time, x: $0.x, y: $0.y) }
        calculated = r.calculated
    }

    /// The part of `line` up to `time`, ending exactly where the ball is then.
    static func upTo(_ time: Double, _ line: [FlightPoint]) -> [CGPoint] {
        var shown = line.prefix { $0.time <= time }.map { CGPoint(x: $0.x, y: $0.y) }
        if let next = line.dropFirst(shown.count).first, shown.count > 0 {
            let before = line[shown.count - 1], part = (time - before.time) / max(next.time - before.time, 1e-6)
            shown.append(CGPoint(x: before.x + part * (next.x - before.x), y: before.y + part * (next.y - before.y)))
        }
        return shown
    }
}

/// Saves a copy of the clip with the ball's flight drawn on it, with its sound.
/// If the clip stops before the ball lands, the last frame is held until then.
public func drawTracer(on clip: ClipInfo, _ report: ClipReport, to url: URL, progress: (@Sendable (Double) -> Void)? = nil) async throws {
    guard let path = TracerPath(report) else { throw ToolError("No ball was found in this video.") }
    let silent = url.deletingPathExtension().appendingPathExtension("silent.mov")
    defer { try? FileManager.default.removeItem(at: silent) }
    let first = try await drawFrames(clip, path, to: silent, progress)
    try Task.checkCancellation()
    try? FileManager.default.removeItem(at: url)
    if try await !addSound(from: clip, startingAt: first, to: silent, saveAs: url) {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: silent, to: url)
    }
    progress?(1)
}

private func drawFrames(_ clip: ClipInfo, _ path: TracerPath, to url: URL, _ progress: (@Sendable (Double) -> Void)?) async throws -> CMTime {
    let w = clip.width & ~1, h = clip.height & ~1, unit = CGFloat(max(w, h)) / 1920
    let writer = try MovieWriter(url: url, width: w, height: h, format: kCVPixelFormatType_32BGRA,
                                 bitRate: min(50_000_000, w * h * 10), standardColor: true)
    let pool = try makePool(w, h, kCVPixelFormatType_32BGRA)
    var made: VTPixelTransferSession?
    VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &made)
    guard let transfer = made else { throw ToolError("Could not prepare the video.") }
    // iPhones record in HDR by default. The line is drawn in standard colour, so the picture is converted too.
    for (key, value) in [(kVTPixelTransferPropertyKey_DestinationColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
                         (kVTPixelTransferPropertyKey_DestinationTransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
                         (kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
        VTSessionSetProperty(transfer, key: key, value: value)
    }
    let end = max(clip.duration, (path.landing?.time ?? 0) + 1)
    var final: (time: CMTime, source: CVPixelBuffer)?, first: CMTime?

    func draw(_ time: CMTime, _ source: CVPixelBuffer) throws {
        try Task.checkCancellation()
        progress?(0.98 * min(1, max(0, time.seconds / end)))
        let buffer = try takeBuffer(pool)
        guard VTPixelTransferSessionTransferImage(transfer, from: source, to: buffer) == noErr else {
            throw ToolError("Could not prepare a frame of the video.")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let g = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.itur_709)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw ToolError("Could not draw on the video.") }
        g.translateBy(x: 0.5, y: CGFloat(h) - 0.5)
        g.scaleBy(x: 1, y: -1)
        path.draw(in: g, at: time.seconds, unit: unit)
        try writer.append(buffer, at: time)
    }

    try forEachFrame(of: clip) { _, time, source in
        first = first ?? time
        try draw(time, source)
        final = (time, source)
    }
    if let final, let landing = path.landing, landing.time > final.time.seconds {
        for f in 1...max(1, Int((landing.time + 1 - final.time.seconds) * clip.fps)) {
            try draw(final.time + CMTime(seconds: Double(f) / clip.fps, preferredTimescale: 60000), final.source)
        }
    }
    try await writer.finish()
    return first ?? .zero
}

extension TracerPath {
    static let lineColor = CGColor(red: 1, green: 0.84, blue: 0.1, alpha: 1)

    /// Draws the flight so far. The origin is the top left of the picture.
    func draw(in g: CGContext, at time: Double, unit: CGFloat) {
        let solid = Self.upTo(time, seen)
        guard let start = solid.first, var head = solid.last else { return }
        let dashed = seen.last.map { time > $0.time ? Self.upTo(time, [$0] + calculated) : [] } ?? []
        if let last = dashed.last { head = last }
        g.setLineCap(.round)
        g.setLineJoin(.round)
        for (width, color) in [(8 * unit, CGColor(gray: 0, alpha: 0.35)), (5 * unit, Self.lineColor)] {
            g.setStrokeColor(color)
            g.setLineWidth(width)
            g.setLineDash(phase: 0, lengths: [])
            g.addPath(Self.smooth(solid.count > 1 ? solid : [start, start]))
            g.strokePath()
            if dashed.count > 1 {
                g.setLineDash(phase: 0, lengths: [12 * unit, 12 * unit])
                g.addPath(Self.smooth(dashed))
                g.strokePath()
            }
        }
        g.setLineDash(phase: 0, lengths: [])
        if let landing, time >= landing.time {
            let grow = min(1, CGFloat((time - landing.time) / 0.4)), wide = (10 + 24 * grow) * unit
            g.setStrokeColor(Self.lineColor)
            g.setLineWidth(4 * unit)
            g.strokeEllipse(in: CGRect(x: landing.x - wide, y: landing.y - wide * 0.35, width: 2 * wide, height: 0.7 * wide))
        }
        g.setFillColor(CGColor(gray: 1, alpha: 1))
        g.fillEllipse(in: CGRect(x: head.x - 6 * unit, y: head.y - 6 * unit, width: 12 * unit, height: 12 * unit))
    }

    /// A curve through the middle of each piece, so small steps do not show.
    private static func smooth(_ p: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: p[0])
        for (a, b) in zip(p.dropFirst(), p.dropFirst(2)) {
            path.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
        }
        path.addLine(to: p[p.count - 1])
        return path
    }
}

/// Joins the clip's sound to the new picture. Returns false if it has none that can be copied.
private func addSound(from clip: ClipInfo, startingAt first: CMTime, to picture: URL, saveAs url: URL) async throws -> Bool {
    guard let sound = try await clip.asset.loadTracks(withMediaType: .audio).first else { return false }
    let drawn = AVURLAsset(url: picture), mix = AVMutableComposition()
    guard let video = try await drawn.loadTracks(withMediaType: .video).first,
          let videoTrack = mix.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
          let soundTrack = mix.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return false }
    let whole = try await video.load(.timeRange), heard = try await sound.load(.timeRange)
    try videoTrack.insertTimeRange(whole, of: video, at: .zero)
    let used = CMTimeRange(start: first, duration: whole.duration).intersection(heard)
    guard used.duration > .zero else { return false }
    try soundTrack.insertTimeRange(used, of: sound, at: used.start - first)
    guard let export = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetPassthrough) else { return false }
    export.outputURL = url
    export.outputFileType = .mov
    await export.export()
    // -11847 is AVError.operationInterrupted, which only iOS has a name for: the app left the screen.
    if let error = export.error as? AVError, error.code == .diskFull || error.code.rawValue == -11847 { throw error }
    return export.status == .completed
}
