import AVFoundation
import GolfTrackCore
import Observation
import PhotosUI
import SwiftUI

/// One video on its way from the photo library to a finished clip with the flight drawn on it.
@MainActor @Observable
final class ShotModel {
    enum Step: String { case loading = "Getting the video", finding = "Looking for the ball", drawing = "Drawing the flight" }
    struct Work { var step: Step; var part: Double; var picture: UIImage? }
    struct Finished { var url: URL; var size: CGSize; var hasCalculatedPart: Bool }
    enum Problem {
        case noBall, tooLong, unreadable, other(String)
    }
    enum Stage {
        case home, working(Work), done(Finished), failed(Problem)
        var name: String {
            switch self { case .home: "home"; case .working: "working"; case .done: "done"; case .failed: "failed" }
        }
    }

    static let longest = 60.0
    private(set) var stage = Stage.home
    private var task: Task<Void, Never>?
    private var wasAway = false
    /// Every video gets its own folder in here, so one that was cancelled cannot touch the next.
    private nonisolated static let store = FileManager.default.temporaryDirectory.appendingPathComponent("shots", isDirectory: true)
    private var folder: URL?

    init() { try? FileManager.default.removeItem(at: Self.store) }

    func open(_ item: PhotosPickerItem) {
        start {
            // A failed download throws an error that only has a number in it.
            guard let picked = try? await item.loadTransferable(type: PickedVideo.self) else { throw Stop.unreadable }
            return picked.url
        }
    }

    func open(_ url: URL) { start { url } }

    func reset() {
        clear()
        stage = .home
    }

    /// iOS takes the video hardware away from apps that are not on screen, which stops the work.
    func leftScreen() { wasAway = true }

    private func clear() {
        task?.cancel()
        task = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    private enum Stop: Error { case noBall, tooLong, unreadable }

    private func start(_ load: @escaping () async throws -> URL) {
        clear()
        let folder = Self.newFolder()
        self.folder = folder
        stage = .working(Work(step: .loading, part: 0))
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task {
            var original: URL?
            defer {
                if let original, original.path.hasPrefix(Self.store.path) { try? FileManager.default.removeItem(at: original.deletingLastPathComponent()) }
                if Task.isCancelled { try? FileManager.default.removeItem(at: folder) } else { UIApplication.shared.isIdleTimerDisabled = false }
            }
            while !Task.isCancelled {
                wasAway = false
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let source: URL
                    if let original { source = original } else { source = try await load(); original = source }
                    let finished = try await make(from: source, in: folder)
                    try Task.checkCancellation()
                    stage = .done(finished)
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    let canRetry = if case Stop.noBall = error { false } else if case Stop.tooLong = error { false } else { true }
                    guard wasAway, canRetry else { stage = .failed(Self.problem(for: error)); return }
                    // Nothing is wrong with the video: start again when the app is back on screen.
                    while UIApplication.shared.applicationState != .active, !Task.isCancelled { try? await Task.sleep(for: .seconds(0.3)) }
                }
            }
        }
    }

    private nonisolated static func newFolder() -> URL { store.appendingPathComponent(UUID().uuidString, isDirectory: true) }

    private static func problem(for error: Error) -> Problem {
        switch error {
        case Stop.noBall: .noBall
        case Stop.tooLong: .tooLong
        case Stop.unreadable: .unreadable
        case let error as ToolError: .other(error.description)
        default: .other(error.localizedDescription)
        }
    }

    private func make(from url: URL, in folder: URL) async throws -> Finished {
        try Task.checkCancellation()
        let clip = try await openClip(url)
        guard clip.duration <= Self.longest else { throw Stop.tooLong }
        let picture = await Self.picture(of: url)
        try Task.checkCancellation()
        stage = .working(Work(step: .finding, part: 0, picture: picture))
        let report = try await Self.find(clip) { [weak self] part in Task { @MainActor in self?.advance(.finding, part * 0.6, folder) } }
        guard report.comparison.best != nil else { throw Stop.noBall }
        advance(.drawing, 0.6, folder)
        let out = folder.appendingPathComponent("Golf shot.mov")
        try await Self.draw(clip, report, out) { [weak self] part in Task { @MainActor in self?.advance(.drawing, 0.6 + part * 0.4, folder) } }
        return Finished(url: out, size: CGSize(width: clip.width, height: clip.height), hasCalculatedPart: !report.calculated.isEmpty)
    }

    /// Only moves forward: late or repeated messages, or ones about an earlier video, are ignored.
    private func advance(_ step: Step, _ part: Double, _ folder: URL) {
        guard folder == self.folder, case .working(var work) = stage, part >= work.part, !(work.step == .drawing && step == .finding) else { return }
        work.step = step
        work.part = part
        stage = .working(work)
    }

    private nonisolated static func find(_ clip: ClipInfo, _ progress: @escaping @Sendable (Double) -> Void) async throws -> ClipReport {
        var options = AnalyzeOptions()
        options.apple = false
        options.progress = everyPercent(progress)
        return try findShot(in: clip, options)
    }

    private nonisolated static func draw(_ clip: ClipInfo, _ report: ClipReport, _ url: URL,
                                         _ progress: @escaping @Sendable (Double) -> Void) async throws {
        try await drawTracer(on: clip, report, to: url, progress: everyPercent(progress))
    }

    /// Frames come far faster than the screen needs to change.
    private nonisolated static func everyPercent(_ body: @escaping @Sendable (Double) -> Void) -> @Sendable (Double) -> Void {
        nonisolated(unsafe) var last = -1.0
        return { part in
            guard abs(part - last) >= 0.01 || part >= 1 else { return }
            last = part
            body(part)
        }
    }

    private nonisolated static func picture(of url: URL) async -> UIImage? {
        let maker = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: 1200, height: 1200)
        return try? await UIImage(cgImage: maker.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image)
    }

    private struct PickedVideo: Transferable {
        let url: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { received in
                let kind = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
                let folder = ShotModel.newFolder(), copy = folder.appendingPathComponent("original." + kind)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: received.file, to: copy)
                return PickedVideo(url: copy)
            }
        }
    }
}
