import SwiftUI

@main
struct GolfTracerApp: App {
    @State private var shot = ShotModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView(shot: shot)
                .task {
                    #if DEBUG
                    if let path = UserDefaults.standard.string(forKey: "openVideo") { shot.open(URL(fileURLWithPath: path)) }
                    #endif
                }
                .onChange(of: phase) { _, now in if now == .background { shot.leftScreen() } }
        }
    }
}

struct RootView: View {
    var shot: ShotModel

    var body: some View {
        Group {
            switch shot.stage {
            case .home: HomeView(shot: shot)
            case .working(let work): WorkingView(shot: shot, work: work)
            case .done(let video): ResultView(shot: shot, video: video)
            case .failed(let problem): ProblemView(shot: shot, problem: problem)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: shot.stage.name)
    }
}

extension Color {
    static let fairway = Color(red: 0.051, green: 0.278, blue: 0.2)
    static let hill = Color(red: 0.35, green: 0.56, blue: 0.25)
    static let sky = Color(red: 0.84, green: 0.925, blue: 0.965)
    static let tracer = Color(red: 1, green: 0.84, blue: 0.1)
}
