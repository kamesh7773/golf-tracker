import SwiftUI

struct WorkingView: View {
    var shot: ShotModel
    var work: ShotModel.Work
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        FittingScreen(spacing: 28) {
            Group {
                if let picture = work.picture {
                    Image(uiImage: picture).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16))
                } else {
                    RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.08)).aspectRatio(9 / 16, contentMode: .fit)
                }
            }
            .frame(minHeight: 200, maxHeight: textSize.isAccessibilitySize ? 260 : .infinity)
            .accessibilityHidden(true)
            VStack(spacing: 12) {
                Text(work.step.rawValue).font(.title2.weight(.semibold))
                if work.step == .loading {
                    ProgressView().tint(Color.tracer).accessibilityLabel(work.step.rawValue)
                } else {
                    ProgressView(value: work.part).tint(Color.tracer)
                    Text(work.part, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                }
                Text("Keep the app open until this is finished.").font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.75))
            }
            Button("Cancel") { shot.reset() }
                .font(.body.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityIdentifier("cancel")
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .background(Color.fairway.ignoresSafeArea())
    }
}

/// Fills the screen, and scrolls instead of cutting off words when the text is very large.
struct FittingScreen<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if size.isAccessibilitySize {
            ScrollView { VStack(spacing: spacing) { content }.padding(24).frame(maxWidth: .infinity) }
        } else {
            VStack(spacing: spacing) { content }.padding(.horizontal, 24).padding(.vertical, 16)
        }
    }
}
