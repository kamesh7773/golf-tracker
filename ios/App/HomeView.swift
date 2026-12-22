import PhotosUI
import SwiftUI

struct HomeView: View {
    var shot: ShotModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                FlightPicture().frame(height: 330)
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("See where your ball went")
                            .font(.largeTitle.weight(.bold))
                        Text("Pick a video of your shot. The ball's flight is drawn on it for you.")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    ChooseButton(shot: shot, title: "Choose a video")
                    FilmingTips()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 28)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(.systemBackground))
    }
}

struct ChooseButton: View {
    var shot: ShotModel
    var title: String
    @State private var item: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $item, matching: .videos, preferredItemEncoding: .current) {
            Label(title, systemImage: "video.badge.plus")
                .font(.title3.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
        }
        .foregroundStyle(.white)
        .background(Color.fairway, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityIdentifier("choose")
        .onChange(of: item) { _, picked in
            guard let picked else { return }
            item = nil
            shot.open(picked)
        }
    }
}

struct FilmingTips: View {
    private let tips = [
        ("iphone.gen3", "Stand the phone behind the ball, pointing where the shot will go. Keep it still."),
        ("speedometer", "Record at 60 frames per second (Settings, Camera, Record Video)."),
        ("timer", "Keep recording until the ball lands. Videos can be up to one minute long."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("For the best result").font(.headline)
            ForEach(tips, id: \.1) { icon, text in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Image(systemName: icon).foregroundStyle(Color.fairway).frame(width: 24).accessibilityHidden(true)
                    Text(text).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// A shot over a fairway: the solid part is what the camera sees, the dashed part is worked out.
struct FlightPicture: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var shown = 0.0

    var body: some View {
        GeometryReader { space in
            let w = space.size.width, h = space.size.height
            ZStack {
                LinearGradient(colors: [Color(red: 0.55, green: 0.78, blue: 0.93), .sky], startPoint: .top, endPoint: .bottom)
                Hill(rise: 0.6, dip: 0.66).fill(Color.hill.opacity(0.55))
                Hill(rise: 0.72, dip: 0.64).fill(Color.hill)
                Hill(rise: 0.86, dip: 0.93).fill(Color.fairway)
                Flight().trim(from: 0, to: min(shown, 0.55))
                    .stroke(Color.tracer, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                Flight().trim(from: 0.55, to: max(0.55, shown))
                    .stroke(Color.tracer, style: StrokeStyle(lineWidth: 6, lineCap: .round, dash: [12, 13]))
                Ellipse().stroke(Color.tracer, lineWidth: 3).frame(width: 34, height: 12)
                    .position(x: 0.3 * w, y: 0.69 * h).opacity(shown >= 1 ? 1 : 0)
            }
        }
        .shadow(color: .black.opacity(0.12), radius: 0)
        .clipped()
        .accessibilityHidden(true)
        .onAppear {
            if still { shown = 1 } else { withAnimation(.timingCurve(0.15, 0.6, 0.5, 1, duration: 2.2).delay(0.3)) { shown = 1 } }
        }
    }

    private struct Flight: Shape {
        func path(in r: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: 0.74 * r.width, y: 0.95 * r.height))
                p.addCurve(to: CGPoint(x: 0.3 * r.width, y: 0.69 * r.height),
                           control1: CGPoint(x: 0.6 * r.width, y: -0.12 * r.height), control2: CGPoint(x: 0.36 * r.width, y: 0.12 * r.height))
            }
        }
    }

    private struct Hill: Shape {
        var rise, dip: Double
        func path(in r: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: 0, y: rise * r.height))
                p.addCurve(to: CGPoint(x: r.width, y: dip * r.height),
                           control1: CGPoint(x: 0.35 * r.width, y: (rise - 0.08) * r.height),
                           control2: CGPoint(x: 0.6 * r.width, y: (dip + 0.08) * r.height))
                p.addLine(to: CGPoint(x: r.width, y: r.height))
                p.addLine(to: CGPoint(x: 0, y: r.height))
            }
        }
    }
}
