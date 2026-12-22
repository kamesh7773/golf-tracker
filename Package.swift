// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "golf-tracker",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "GolfTrackCore", targets: ["GolfTrackCore"])],
    targets: [
        .target(name: "CDiff", cSettings: [.unsafeFlags(["-O3"])]),
        .target(name: "GolfTrackCore", dependencies: ["CDiff"], swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .executableTarget(name: "golftrack", dependencies: ["GolfTrackCore"]),
        .testTarget(name: "GolfTrackCoreTests", dependencies: ["GolfTrackCore"]),
    ]
)
