# Golf Tracer for iPhone

Choose a video of a golf shot, and the app draws the ball's flight on it. Then
save or share it. Everything happens on the phone; nothing is uploaded.

It uses the same tracking code as the test tool (`../Sources/GolfTrackCore`), so
a fix there also reaches the app.

## Put it on your iPhone

1. Open `GolfTracer.xcodeproj` in Xcode.
2. Click GolfTracer at the top of the left list, then Signing & Capabilities,
   and choose your Team. If Xcode says the bundle identifier is taken, change it.
3. Connect the iPhone, choose it at the top of the window, and press Run.

## Change the project

`GolfTracer.xcodeproj` is made from `project.yml`. After adding files, run
`xcodegen generate` in this folder. `swift icon.swift` redraws the icon.

## Tests

    xcrun simctl addmedia booted shot.mp4
    TEST_RUNNER_CLIP=/full/path/shot.mp4 xcodebuild -project GolfTracer.xcodeproj \
        -scheme GolfTracer -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

Use a clip in which the test tool finds the ball.
