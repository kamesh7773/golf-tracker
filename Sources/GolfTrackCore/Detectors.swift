import AVFoundation
import CDiff
import Vision

public struct Region {
    public var x = 0.0, y = 0.0, w = 1.0, h = 1.0
    public init(x: Double = 0, y: Double = 0, w: Double = 1, h: Double = 1) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }
    func contains(_ px: Double, _ py: Double) -> Bool { px >= x && px <= x + w && py >= y && py <= y + h }
}

/// Finds small things that moved by comparing each frame with four neighbours.
final class FrameDiff {
    private let width, height, gap: Int
    private let region: Region
    private var ring: [[UInt8]] = []
    private var residual: [UInt8]
    private var blobs = [CDBlob](repeating: CDBlob(), count: 600)
    private(set) var frames: [[Candidate]] = []

    init(width: Int, height: Int, fps: Double, region: Region) {
        self.width = width; self.height = height; self.region = region
        gap = max(1, Int((fps / 45).rounded()))
        residual = [UInt8](repeating: 0, count: width * height)
    }

    func add(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        var luma = [UInt8](repeating: 0, count: width * height)
        luma.withUnsafeMutableBytes { target in
            for row in 0..<height {
                memcpy(target.baseAddress! + row * width, base + row * stride, width)
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        ring.append(luma)
        frames.append([])
        if ring.count > 4 * gap + 1 { ring.removeFirst() }
        if ring.count == 4 * gap + 1 { frames[frames.count - 1 - 2 * gap] = compare() }
    }

    private func compare() -> [Candidate] {
        let count = width * height
        cd_residual(ring[2 * gap], ring[0], ring[gap], ring[3 * gap], ring[4 * gap], &residual, Int32(count))
        let tile = Int32(max(width, height) / 16)
        cd_clean(&residual, Int32(width), Int32(height), tile, 9, tile * tile / 60)
        let maxArea = Int32(Double(width * height) * 0.0012)
        let n = cd_blobs(&residual, Int32(width), Int32(height), maxArea, tile, 6, &blobs, Int32(blobs.count))
        return blobs.prefix(Int(n)).compactMap { b in
            let c = Candidate(x: Double(b.x), y: Double(b.y), area: Double(b.area))
            return region.contains(c.x / Double(width), c.y / Double(height)) ? c : nil
        }
    }
}

/// Apple's built-in detector for objects on a parabolic path.
final class AppleTrajectories {
    private let request: VNDetectTrajectoriesRequest
    private let handler = VNSequenceRequestHandler()
    private let width, height: Double
    private let region: Region
    private(set) var refused: [Int] = []
    private(set) var paths: [UUID: [Int: TrackPoint]] = [:]
    private var newest: [UUID: Int] = [:]
    private var times: [Double] = []

    init(width: Int, height: Int, region: Region, length: Int) {
        self.width = Double(width); self.height = Double(height); self.region = region
        request = VNDetectTrajectoriesRequest(frameAnalysisSpacing: .zero, trajectoryLength: length)
        request.objectMaximumNormalizedRadius = 0.03
        request.regionOfInterest = CGRect(x: region.x, y: 1 - region.y - region.h, width: region.w, height: region.h)
    }

    func add(_ buffer: CVPixelBuffer, index: Int, time: CMTime) throws {
        times.append(time.seconds)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format!, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { throw ToolError("Could not hand a frame to Apple's detector.") }
        do { try handler.perform([request], on: sample, orientation: .up) } catch { refused.append(index); return }
        for path in request.results ?? [] { record(path) }
    }

    /// Apple repeats a path while it waits for new points and skips frames it
    /// could not use. Only the time of a path's newest point is dependable.
    private func record(_ path: VNTrajectoryObservation) {
        let end = frame(at: path.timeRange.end.seconds)
        guard newest[path.uuid] != end else { return }
        let isNew = newest[path.uuid] == nil
        newest[path.uuid] = end
        let points = path.detectedPoints.map { p in
            (x: (region.x + p.x * region.w) * width, y: (region.y + (1 - p.y) * region.h) * height)
        }
        guard let last = points.last else { return }
        let radius = Double(path.movingAverageRadius) * width * region.w
        var placed = [(end, last)]
        if isNew {
            let start = frame(at: path.timeRange.start.seconds)
            placed = Array(zip(Self.likelyFrames(points.map { ($0.x, $0.y) }, from: start, to: end), points))
        }
        for (f, p) in placed {
            paths[path.uuid, default: [:]][f] = TrackPoint(frame: f, time: times[f], x: p.x, y: p.y, radius: radius)
        }
    }

    private func frame(at time: Double) -> Int {
        times.indices.min { abs(times[$0] - time) < abs(times[$1] - time) }!
    }

    /// Picks which frames the points came from: the choice with the steadiest
    /// speed, preferring slowing down because a ball flying away does that.
    static func likelyFrames(_ p: [(Double, Double)], from start: Int, to end: Int) -> [Int] {
        guard p.count > 2, end - start >= p.count - 1 else { return (0..<p.count).map { max(0, end - p.count + 1 + $0) } }
        var best: [Int] = [], bestCost = Double.infinity
        func extend(_ frames: [Int], _ previous: Double?, _ cost: Double) {
            guard cost < bestCost else { return }
            let i = frames.count
            if i == p.count { best = frames; bestCost = cost; return }
            let choices = i == p.count - 1 ? end...end : (frames[i - 1] + 1)...(end - (p.count - 1 - i))
            for f in choices {
                let gap = Double(f - frames[i - 1])
                let speed = log(hypot(p[i].0 - p[i - 1].0, p[i].1 - p[i - 1].1) / gap + 1)
                let change = previous.map { speed - $0 } ?? 0
                extend(frames + [f], speed, cost + change * change * (change > 0 ? 4 : 1))
            }
        }
        extend([start], nil, 0)
        return best
    }

    func tracks() -> [Track] {
        paths.values.compactMap { dictionary -> Track? in
            let points = dictionary.values.sorted { $0.frame < $1.frame }
            guard points.count >= 5 else { return nil }
            let score = TrackBuilder.score(points, width: width)
            return score > 0 ? Track(points: points, score: score) : nil
        }.sorted { $0.score > $1.score }
    }
}
