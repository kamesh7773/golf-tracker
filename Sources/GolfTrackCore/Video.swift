import AVFoundation
import VideoToolbox

public struct ToolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ text: String) { description = text }
}

public struct ClipInfo {
    public let url: URL
    public let fps: Double
    public let duration: Double
    public let width: Int
    public let height: Int
    let track: AVAssetTrack
    let asset: AVURLAsset
    let quarterTurns: Int
}

public func openClip(_ url: URL) async throws -> ClipInfo {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw ToolError("\(url.lastPathComponent) has no video in it.")
    }
    let (size, transform, fps, range) = try await track.load(
        .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange)
    // b and d, not a, so that a mirrored video is not taken for one that is upside down.
    let angle = atan2(Double(transform.b), Double(transform.d)) * 180 / .pi
    let turns = ((Int((angle / 90).rounded()) % 4) + 4) % 4
    let swap = turns % 2 == 1
    return ClipInfo(
        url: url, fps: Double(fps), duration: range.duration.seconds,
        width: Int(swap ? size.height : size.width), height: Int(swap ? size.width : size.height),
        track: track, asset: asset, quarterTurns: turns)
}

/// Calls `body` with every decoded frame, already turned the right way up.
public func forEachFrame(
    of clip: ClipInfo, from start: Double? = nil, to end: Double? = nil,
    _ body: (Int, CMTime, CVPixelBuffer) throws -> Void
) throws {
    let reader = try AVAssetReader(asset: clip.asset)
    if start != nil || end != nil {
        let from = CMTime(seconds: start ?? 0, preferredTimescale: 60000)
        let to = CMTime(seconds: end ?? clip.duration + 1, preferredTimescale: 60000)
        reader.timeRange = CMTimeRange(start: from, end: to)
    }
    let output = AVAssetReaderTrackOutput(
        track: clip.track,
        outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else {
        throw reader.error ?? ToolError("Could not read \(clip.url.lastPathComponent).")
    }
    let rotator = try clip.quarterTurns == 0 ? nil : Rotator(clip: clip)
    var index = 0
    var more = true
    while more {
        try autoreleasepool {
            guard let sample = output.copyNextSampleBuffer() else { more = false; return }
            guard let raw = CMSampleBufferGetImageBuffer(sample) else { return }
            let upright = try rotator?.rotate(raw) ?? raw
            try body(index, CMSampleBufferGetPresentationTimeStamp(sample), upright)
            index += 1
        }
    }
    if reader.status == .failed {
        throw reader.error ?? ToolError("Reading \(clip.url.lastPathComponent) stopped early.")
    }
}

final class Rotator {
    private var session: VTPixelRotationSession?
    private var pool: CVPixelBufferPool?

    init(clip: ClipInfo) throws {
        VTPixelRotationSessionCreate(kCFAllocatorDefault, &session)
        guard let session else { throw ToolError("Could not prepare video rotation.") }
        let rotation = [kVTRotation_0, kVTRotation_CW90, kVTRotation_180, kVTRotation_CCW90][clip.quarterTurns]
        VTSessionSetProperty(session, key: kVTPixelRotationPropertyKey_Rotation, value: rotation)
        pool = try makePool(clip.width, clip.height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
    }

    func rotate(_ source: CVPixelBuffer) throws -> CVPixelBuffer {
        let target = try takeBuffer(pool!)
        guard VTPixelRotationSessionRotateImage(session!, source, target) == noErr else {
            throw ToolError("Could not rotate a video frame.")
        }
        return target
    }
}

func makePool(_ width: Int, _ height: Int, _ format: OSType) throws -> CVPixelBufferPool {
    var pool: CVPixelBufferPool?
    CVPixelBufferPoolCreate(
        nil, nil,
        [
            kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [:],
            kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary, &pool)
    guard let pool else { throw ToolError("Could not reserve memory for video frames.") }
    return pool
}

func takeBuffer(_ pool: CVPixelBufferPool) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
    guard let buffer else { throw ToolError("Ran out of memory for video frames.") }
    return buffer
}

/// Writes H.264 video from pixel buffers.
final class MovieWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var started = false

    init(url: URL, width: Int, height: Int, format: OSType, bitRate: Int,
         transform: CGAffineTransform = .identity, standardColor: Bool = false) throws {
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(url: url, fileType: .mov)
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitRate],
        ]
        if standardColor {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.transform = transform
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: format,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
    }

    func append(_ buffer: CVPixelBuffer, at time: CMTime) throws {
        if !started {
            guard writer.startWriting() else { throw writer.error ?? ToolError("Could not start writing video.") }
            writer.startSession(atSourceTime: time)
            started = true
        }
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw writer.error ?? ToolError("Writing video failed.") }
            usleep(500)
        }
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? ToolError("Writing video failed.")
        }
    }

    func finish() async throws {
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? ToolError("Writing video failed.") }
    }
}
