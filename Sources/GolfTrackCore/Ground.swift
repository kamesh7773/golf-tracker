import AVFoundation
import VideoToolbox
import Vision

/// Where the grass ends in every column of a picture, or `.nan` when unsure.
/// Two very different ways must agree. Each is wrong now and then, one mostly too
/// low and the other mostly too high, but rarely both in the same place.
func groundTop(rgb: [UInt8], width: Int, height: Int, person: [UInt8]) -> [Double] {
    zip(groundTopByShape(rgb: rgb, width: width, height: height, person: person),
        groundTopByColor(rgb: rgb, width: width, height: height, person: person)).map { shape, color in
        abs(shape - color) <= 0.04 * Double(height) ? shape : .nan
    }
}

/// Finds where the grass ends in the distance, so the flight can stop where the
/// ball meets it. Looks at a small copy of a few frames.
struct GroundEdge {
    private static let longest = 960
    private var tops: [[Double]] = []
    /// Columns where a person stands in front of the edge, so it is only an estimate there.
    private var hidden: [[Bool]] = []
    private var width = 1.0, height = 1.0

    mutating func add(_ buffer: CVPixelBuffer) {
        width = Double(CVPixelBufferGetWidth(buffer)); height = Double(CVPixelBufferGetHeight(buffer))
        let scale = min(1, Double(Self.longest) / max(width, height))
        guard let small = Self.shrink(buffer, Int(width * scale), Int(height * scale)) else { return }
        let w = CVPixelBufferGetWidth(small), h = CVPixelBufferGetHeight(small)
        let people = Self.people(in: small, w, h)
        CVPixelBufferLockBaseAddress(small, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(small, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(small)!.assumingMemoryBound(to: UInt8.self), stride = CVPixelBufferGetBytesPerRow(small)
        var rgb = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h { for x in 0..<w { for k in 0..<3 { rgb[3 * (y * w + x) + k] = base[y * stride + 4 * x + 2 - k] } } }
        let top = groundTop(rgb: rgb, width: w, height: h, person: people)
        guard top.contains(where: { !$0.isNaN }) else { return }
        tops.append(top)
        let covered = top.indices.map { x in
            guard !top[x].isNaN else { return true }
            let y = Int(top[x])
            return (max(0, y - h / 50)...min(h - 1, y + h / 50)).contains { people[$0 * w + x] > 0 }
        }
        // Close to a person, as between raised arms and the head, the edge is an estimate too.
        let near = w * 3 / 100
        hidden.append(covered.indices.map { covered[max(0, $0 - near)...min(w - 1, $0 + near)].contains(true) })
    }

    /// How far down the picture the grass ends at this place across it, if known.
    /// Behind a tree or a person it follows the clear parts on both sides. The frames
    /// that show it clearly closest to this place count, and of those the middle answer.
    func edge(at x: Double) -> Double? {
        var answers: [(y: Double, gap: Double)] = []
        for (top, hidden) in zip(tops, hidden) {
            let scale = Double(top.count) / width, column = min(top.count - 1, max(0, Int(x * scale)))
            let left = hidden[...column].lastIndex(of: false), right = hidden[column...].firstIndex(of: false)
            guard let l = left ?? right, let r = right ?? left else { continue }
            let part = l == r ? 0 : Double(column - l) / Double(r - l)
            answers.append(((top[l] + (top[r] - top[l]) * part) / scale, Double(max(abs(column - l), abs(r - column))) / scale))
        }
        guard let nearest = answers.map(\.gap).min() else { return nil }
        let good = answers.filter { $0.gap <= 1.5 * nearest + 0.02 * width }.map(\.y).sorted()
        return good[good.count / 2]
    }

    private static func shrink(_ buffer: CVPixelBuffer, _ w: Int, _ h: Int) -> CVPixelBuffer? {
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        guard let session, let pool = try? makePool(w, h, kCVPixelFormatType_32BGRA), let small = try? takeBuffer(pool) else { return nil }
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
        return VTPixelTransferSessionTransferImage(session, from: buffer, to: small) == noErr ? small : nil
    }

    /// 255 where a person is. All 0 if the device cannot tell, as in the simulator.
    private static func people(in buffer: CVPixelBuffer, _ w: Int, _ h: Int) -> [UInt8] {
        var mask = [UInt8](repeating: 0, count: w * h)
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try? VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])
        guard let found = request.results?.first?.pixelBuffer else { return mask }
        CVPixelBufferLockBaseAddress(found, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(found, .readOnly) }
        let mw = CVPixelBufferGetWidth(found), mh = CVPixelBufferGetHeight(found), stride = CVPixelBufferGetBytesPerRow(found)
        let base = CVPixelBufferGetBaseAddress(found)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h { for x in 0..<w where base[(y * mh / h) * stride + x * mw / w] > 100 { mask[y * w + x] = 255 } }
        return mask
    }
}
