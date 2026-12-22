import AVFoundation
import CoreText
import VideoToolbox

let appleColor = CGColor(red: 1, green: 0.1, blue: 0.9, alpha: 1)
let calculatedColor = CGColor(red: 1, green: 0.85, blue: 0.1, alpha: 1)
let comparisonColor = CGColor(red: 0.2, green: 1, blue: 0.2, alpha: 1)

func render(_ clip: ClipInfo, _ report: ClipReport, to url: URL, _ o: AnalyzeOptions) async throws {
    let w = clip.width & ~1, h = clip.height & ~1
    let writer = try MovieWriter(url: url, width: w, height: h, format: kCVPixelFormatType_32BGRA, bitRate: min(40_000_000, w * h * 10))
    let pool = try makePool(w, h, kCVPixelFormatType_32BGRA)
    var transfer: VTPixelTransferSession?
    VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
    let unit = CGFloat(max(w, h)) / 1920
    let paths = [(report.comparison.best, comparisonColor, 15 * unit), (report.apple.best, appleColor, 22 * unit)]
        .compactMap { track, color, size in track.map { ($0, Dictionary(uniqueKeysWithValues: $0.points.map { ($0.frame, $0) }), color, size) } }

    let others = report.comparison.tracks.filter { $0.points != report.comparison.best?.points }

    var final: (index: Int, time: CMTime, source: CVPixelBuffer)?

    func draw(_ index: Int, _ time: CMTime, _ source: CVPixelBuffer, held: Bool) throws {
        let buffer = try takeBuffer(pool)
        guard VTPixelTransferSessionTransferImage(transfer!, from: source, to: buffer) == noErr else {
            throw ToolError("Could not prepare a frame for the marked video.")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let g = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw ToolError("Could not draw on the marked video.") }

        func flip(_ p: TrackPoint) -> CGPoint { CGPoint(x: p.x + 0.5, y: Double(h) - p.y - 0.5) }

        if let here = paths.lazy.compactMap({ $0.1[index] }).first {
            let side = 60 * unit, box = 300 * unit
            let crop = CGRect(x: here.x - side / 2, y: here.y - side / 2, width: side, height: side).integral
            if let image = g.makeImage()?.cropping(to: crop) {
                let target = CGRect(x: CGFloat(w) - box - 20 * unit, y: CGFloat(h) - box - 20 * unit, width: box, height: box)
                g.interpolationQuality = .none
                g.draw(image, in: target)
                g.setStrokeColor(CGColor(gray: 1, alpha: 1)); g.setLineWidth(2 * unit); g.stroke(target)
                label(g, "close-up", at: CGPoint(x: target.minX, y: target.minY - 30 * unit), 22 * unit, CGColor(gray: 1, alpha: 1))
            }
        }
        g.setStrokeColor(CGColor(gray: 0.75, alpha: 0.6)); g.setLineWidth(unit)
        for track in others where track.first.frame < index && track.last.frame >= index {
            g.addLines(between: track.points.filter { $0.frame <= index }.map(flip)); g.strokePath()
        }
        for (track, byFrame, color, size) in paths {
            g.setStrokeColor(color.copy(alpha: 0.8)!); g.setLineWidth(3 * unit)
            let past = track.points.filter { $0.frame <= index }
            if past.count > 1 { g.addLines(between: past.map(flip)); g.strokePath() }
            if let p = byFrame[index] {
                let c = flip(p)
                g.setStrokeColor(color); g.setLineWidth(2.5 * unit)
                g.strokeEllipse(in: CGRect(x: c.x - size, y: c.y - size, width: 2 * size, height: 2 * size))
            }
        }
        let ahead = report.calculated.filter { $0.frame <= index }.map { CGPoint(x: $0.x + 0.5, y: Double(h) - $0.y - 0.5) }
        if let end = report.comparison.best?.last, let here = ahead.last {
            g.setStrokeColor(calculatedColor); g.setLineWidth(3 * unit)
            g.setLineDash(phase: 0, lengths: [9 * unit, 7 * unit])
            g.addLines(between: [flip(end)] + ahead); g.strokePath()
            g.setLineDash(phase: 0, lengths: [])
            g.strokeEllipse(in: CGRect(x: here.x - 9 * unit, y: here.y - 9 * unit, width: 18 * unit, height: 18 * unit))
        }
        let top = CGFloat(h) - 45 * unit
        label(g, String(format: "frame %d   %.2f s", index, time.seconds), at: CGPoint(x: 20 * unit, y: top), 28 * unit, CGColor(gray: 1, alpha: 1))
        label(g, "Frame comparison (green)", at: CGPoint(x: 20 * unit, y: top - 38 * unit), 24 * unit, comparisonColor)
        label(g, "Calculated, not seen (yellow)", at: CGPoint(x: 20 * unit, y: top - 72 * unit), 24 * unit, calculatedColor)
        label(g, "Apple (pink)", at: CGPoint(x: 20 * unit, y: top - 106 * unit), 24 * unit, appleColor)
        label(g, "Other movement (grey)", at: CGPoint(x: 20 * unit, y: top - 140 * unit), 24 * unit, CGColor(gray: 0.8, alpha: 1))
        if held { label(g, "video ended, last frame held", at: CGPoint(x: 20 * unit, y: top - 174 * unit), 24 * unit, CGColor(gray: 1, alpha: 1)) }
        try writer.append(buffer, at: time)
    }

    try forEachFrame(of: clip, from: o.start, to: o.end) { index, time, source in
        try draw(index, time, source, held: false)
        final = (index, time, source)
    }
    // The ball often lands after the video stops, so hold the last frame until then.
    if let final, let landing = report.calculated.last, landing.frame > final.index {
        for f in (final.index + 1)...(landing.frame + Int(clip.fps / 2)) {
            let later = CMTime(seconds: Double(f - final.index) / clip.fps, preferredTimescale: 60000)
            try draw(f, final.time + later, final.source, held: true)
        }
    }
    try await writer.finish()
}

private func label(_ g: CGContext, _ text: String, at p: CGPoint, _ size: CGFloat, _ color: CGColor) {
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ]))
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    g.setFillColor(CGColor(gray: 0, alpha: 0.55))
    g.fill(CGRect(x: p.x - 6, y: p.y - size * 0.3, width: width + 12, height: size * 1.3))
    g.textPosition = p
    CTLineDraw(line, g)
}
