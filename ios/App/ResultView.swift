import AVKit
import Photos
import SwiftUI

struct ResultView: View {
    var shot: ShotModel
    var video: ShotModel.Finished
    @State private var player: AVPlayer?
    @State private var saving = Saving.ready
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize

    enum Saving: Equatable { case ready, busy, saved, refused, failed(String) }

    var body: some View {
        FittingScreen(spacing: 16) {
            VideoPlayer(player: player)
                .aspectRatio(video.size, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .frame(minHeight: 200, maxHeight: textSize.isAccessibilitySize ? 260 : .infinity)
                .accessibilityIdentifier("result")
            Text(video.hasCalculatedPart
                 ? "Solid line: the ball was seen. Dashed line: worked out, so the landing spot is an estimate."
                 : "The line shows where the ball was seen.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            if let message { Text(message).font(.subheadline.weight(.medium)).multilineTextAlignment(.center) }
            if saving == .refused {
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    .font(.body.weight(.semibold)).frame(minHeight: 44)
            }
            let row = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
            row {
                Button { save() } label: {
                    Label(saving == .saved ? "Saved" : "Save", systemImage: saving == .saved ? "checkmark" : "square.and.arrow.down")
                        .frame(maxWidth: .infinity).padding(.vertical, 15)
                }
                .foregroundStyle(Color.fairway)
                .background(Color.tracer, in: RoundedRectangle(cornerRadius: 14))
                .disabled(saving == .busy || saving == .saved)
                .accessibilityIdentifier("save")
                ShareLink(item: video.url) {
                    Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity).padding(.vertical, 15)
                }
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
            }
            .font(.body.weight(.semibold))
            Button("Another video") { shot.reset() }
                .disabled(saving == .busy)
                .font(.body.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityIdentifier("another")
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .background(Color.fairway.ignoresSafeArea())
        .onAppear {
            guard player == nil else { return }
            player = AVPlayer(url: video.url)
            player?.play()
        }
        .onDisappear { player?.pause() }
    }

    private var message: String? {
        switch saving {
        case .refused: "Golf Tracer may not add to your Photos. Use Share to keep this video, or allow Photos in Settings and choose the video again."
        case .failed(let why): "The video was not saved. \(why)"
        default: nil
        }
    }

    private func save() {
        saving = .busy
        Task {
            guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { saving = .refused; return }
            do {
                let url = video.url
                try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
                saving = .saved
            } catch { saving = .failed(error.localizedDescription) }
        }
    }
}

struct ProblemView: View {
    var shot: ShotModel
    var problem: ShotModel.Problem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.largeTitle.weight(.bold)).accessibilityIdentifier("problem")
                    Text(detail).font(.title3).foregroundStyle(.secondary)
                }
                ChooseButton(shot: shot, title: "Choose another video")
                FilmingTips()
                Button("Back to start") { shot.reset() }.font(.body.weight(.semibold)).frame(minHeight: 44)
            }
            .padding(24)
            .padding(.top, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(.systemBackground))
    }

    private var title: String {
        switch problem {
        case .noBall: "No ball found"
        case .tooLong: "This video is too long"
        case .unreadable, .other: "This video did not work"
        }
    }

    private var detail: String {
        switch problem {
        case .noBall: "The ball could not be followed in this video. It works best filmed from behind the ball, with the sky or an even background."
        case .tooLong: "Trim it to under one minute around the shot: open it in Photos, tap Edit, and drag the ends."
        case .unreadable: "It could not be opened. If it is stored in iCloud, check your internet connection and try again."
        case .other(let why): why
        }
    }
}
