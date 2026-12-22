import CDiff
import XCTest
@testable import GolfTrackCore

final class CoreTests: XCTestCase {
    private let builder = TrackBuilder(width: 1920, fps: 60)
    private func times(_ n: Int) -> [Double] { (0..<n).map { Double($0) / 60 } }
    private func ball(_ i: Int) -> Candidate {
        let t = Double(i) / 60
        return Candidate(x: 960 + 120 * t, y: 800 - 900 * t + 500 * t * t, area: max(2, 60 - 2 * Double(i)))
    }

    func testFollowsABallAmongRandomSpecksAndAcrossAGap() throws {
        var rng = Random(state: 5)
        var frames = (0..<40).map { _ in (0..<20).map { _ in Candidate(x: rng.unit() * 1920, y: rng.unit() * 1080, area: 6) } }
        for i in 5..<30 where i != 15 && i != 16 { frames[i].append(ball(i - 5)) }
        let best = try builder.build(frames, times: times(40)).first
        let correct = best?.points.filter { p in
            p.frame >= 5 && p.frame < 30 && hypot(p.x - ball(p.frame - 5).x, p.y - ball(p.frame - 5).y) < 0.01
        }.count ?? 0
        XCTAssertGreaterThanOrEqual(correct, 21)
        XCTAssertLessThanOrEqual((best?.points.count ?? 0) - correct, 2)
    }

    func testIgnoresSomethingThatStaysInPlace() throws {
        let frames = (0..<40).map { i in [Candidate(x: 500 + 3 * sin(Double(i)), y: 400, area: 8)] }
        XCTAssertTrue(try builder.build(frames, times: times(40)).isEmpty)
    }

    func testSteadyMovementIsNotCalledABall() throws {
        let bird = (0..<60).map { i in [Candidate(x: 200 + 4 * Double(i), y: 100, area: 8)] }
        let track = try builder.build(bird, times: times(60)).first
        XCTAssertEqual(track?.looksLikeBall, false)
        let leaving = (0..<40).map { i -> [Candidate] in
            let z = 6 + 0.9 * Double(i)
            return [Candidate(x: 960, y: 300 + 3600 / z, area: max(1, 700 / (z * z)))]
        }
        XCTAssertEqual(try builder.build(leaving, times: times(40)).first?.looksLikeBall, true)
        let clubComingDown = leaving.map { [Candidate(x: 960, y: 1000 - $0[0].y, area: $0[0].area)] }
        XCTAssertEqual(try builder.build(clubComingDown, times: times(40)).first?.looksLikeBall, false)
    }

    func testAStrayJumpDoesNotTurnABirdIntoABall() {
        var points = (0..<60).map { i -> TrackPoint in
            let step = Double(i)
            return TrackPoint(frame: i + 3, time: (step + 3) / 60, x: 300 + 2 * step, y: 130 - step / 4, radius: 1)
        }
        points.insert(TrackPoint(frame: 0, time: 0, x: 790, y: 843, radius: 1), at: 0)
        XCTAssertFalse(Track(points: points, score: 1).looksLikeBall)
    }

    func testAppleFrameMatchingLeavesOutTheSkippedFrame() {
        let position = { (f: Int) in (0.0, 3600 / (4 + Double(f))) }
        let kept = [0, 1, 2, 4, 5, 7]
        XCTAssertEqual(AppleTrajectories.likelyFrames(kept.map(position), from: 0, to: 7), kept)
    }

    func testFollowsTheRealBallFromTheFirstTestClip() throws {
        let seen = [(64, 698, 1176, 80), (65, 676, 1016, 75), (66, 662, 919, 37), (67, 653, 854, 26), (68, 645, 807, 27),
                    (69, 638, 769, 6), (70, 633, 741, 15), (71, 629, 717, 13), (73, 621, 679, 14)]
        var frames = [[Candidate]](repeating: [], count: 90)
        for (f, x, y, a) in seen { frames[f] = [Candidate(x: Double(x), y: Double(y), area: Double(a))] }
        let track = try TrackBuilder(width: 1920, fps: 30).build(frames, times: (0..<90).map { Double($0) / 30 }).first
        XCTAssertEqual(track?.points.map(\.frame), seen.map(\.0))
        XCTAssertEqual(track?.looksLikeBall, true)
    }

    func testFaintSpotSurvivesStrongMovementElsewhere() {
        let w = 64, h = 64
        var residual = [UInt8](repeating: 0, count: w * h)
        for y in 0..<32 { for x in 0..<32 where (x + y) % 3 == 0 { residual[y * w + x] = 200 } }
        residual[50 * w + 50] = 12
        cd_clean(&residual, 64, 64, 32, 9, 20)
        XCTAssertEqual(residual[50 * w + 50], 12)
        XCTAssertEqual(residual[0], 0)
    }

    func testFitRecoversAParabola() {
        let xs = [0.0, 0.1, 0.2, 0.3, 0.4]
        XCTAssertEqual(fit(xs.count, at: 0.6) { (xs[$0], 3 + 2 * xs[$0] - 5 * xs[$0] * xs[$0]) }, 3 + 1.2 - 1.8, accuracy: 1e-9)
    }

    func testResidualKeepsOnlyWhatIsNewInThisFrame() {
        let w = 32, h = 32
        func image(_ spots: [(Int, Int)]) -> [UInt8] {
            var p = [UInt8](repeating: 100, count: w * h)
            for (x, y) in spots { for dy in 0..<2 { for dx in 0..<3 { p[(y + dy) * w + x + dx] = 200 } } }
            return p
        }
        let moving = [(2, 5), (8, 7), (14, 9), (20, 11), (26, 13)]
        let f = moving.map { image([$0, (3, 25)]) }
        var out = [UInt8](repeating: 0, count: w * h)
        cd_residual(f[2], f[0], f[1], f[3], f[4], &out, Int32(w * h))
        var blobs = [CDBlob](repeating: CDBlob(), count: 8)
        cd_clean(&out, 32, 32, 32, 20, 100)
        XCTAssertEqual(cd_blobs(&out, 32, 32, 100, 32, 8, &blobs, 8), 1)
        XCTAssertEqual(blobs[0].x, 15); XCTAssertEqual(blobs[0].y, 9.5)
        XCTAssertEqual(blobs[0].area, 6); XCTAssertEqual(blobs[0].peak, 100)
    }

    /// Every place the ball was seen in the second real clip.
    private let secondClip: [(Int, Double, Double)] = [
        (38, 660.6, 1646.7), (39, 733.6, 1484.2), (40, 761.6, 1358.1), (41, 783.0, 1256.6), (42, 799.9, 1177.7), (43, 812.6,
        1114.5), (44, 823.2, 1062.1), (45, 831.8, 1016.1), (46, 839.4, 976.0), (47, 845.4, 941.2), (48, 851.0, 910.2), (49, 855.4,
        882.0), (50, 859.4, 856.0), (51, 862.7, 832.8), (52, 865.6, 811.7), (53, 867.7, 791.7), (54, 870.9, 774.1), (55, 872.9,
        757.3), (56, 874.6, 741.4), (57, 876.6, 726.8), (58, 878.7, 712.9), (59, 879.4, 699.6), (60, 880.6, 686.9), (61, 882.4,
        675.3), (62, 882.9, 663.4), (63, 884.5, 652.9), (64, 884.9, 643.3), (65, 885.4, 632.9), (66, 886.1, 623.6), (67, 887.1,
        615.2), (68, 887.1, 607.3), (69, 888.0, 598.8), (70, 888.2, 592.1), (71, 889.0, 584.6), (72, 889.5, 577.0), (73, 890.1,
        571.5), (74, 890.0, 565.5), (75, 890.4, 558.8), (76, 890.6, 553.1), (77, 890.5, 548.2), (78, 890.9, 542.3), (79, 891.0,
        537.3), (80, 891.8, 532.2), (81, 891.5, 527.6), (82, 890.8, 523.5), (83, 891.0, 519.2), (84, 891.5, 515.0), (85, 891.0,
        511.5), (86, 891.1, 508.0), (87, 891.2, 504.3), (88, 891.5, 501.5), (89, 891.2, 498.6), (90, 890.5, 495.4), (91, 890.5,
        493.5), (92, 890.5, 491.3), (93, 890.6, 489.2), (94, 890.5, 487.0), (95, 890.7, 485.6), (96, 890.0, 484.0), (97, 889.5,
        483.0), (98, 889.5, 482.0), (99, 890.0, 481.0), (100, 889.9, 480.6), (101, 891.0, 480.0), (102, 889.5, 479.7), (103,
        889.0, 479.0), (104, 889.3, 479.9), (105, 888.0, 480.0), (106, 888.8, 480.8), (107, 890.0, 482.0), (108, 889.0, 485.0),
        (109, 889.0, 486.0), (110, 889.5, 487.0), (111, 887.8, 485.6), (112, 888.2, 487.4), (113, 887.6, 488.7), (114, 887.5,
        490.5), (115, 887.2, 492.4), (116, 886.8, 494.7), (117, 886.8, 496.6), (118, 886.0, 499.5), (119, 885.6, 502.0), (120,
        885.3, 504.9), (121, 884.8, 508.0), (122, 884.4, 510.8), (123, 884.0, 514.3), (124, 883.7, 517.5), (125, 883.5, 521.1),
        (126, 883.1, 524.9), (127, 882.7, 528.8), (128, 882.5, 533.0), (129, 882.4, 537.0), (130, 881.9, 541.5), (131, 881.5,
        546.0), (132, 881.1, 550.6), (133, 880.5, 554.9), (134, 880.4, 560.4)
    ]
    private var secondClipPoints: [TrackPoint] {
        secondClip.map { TrackPoint(frame: $0.0, time: Double($0.0) / 30, x: $0.1, y: $0.2, radius: 1.5) }
    }

    func testCalculatesTheWayDownFromTheFirstSecondOfARealShot() throws {
        let all = secondClipPoints
        let seen = all.filter { $0.time <= all[0].time + 1 }
        let fit = try XCTUnwrap(FlightFit(seen, width: 1080, height: 1920, tee: Tee(x: 692, y: 1654, diameter: 20)))
        let end = fit.place(at: [all.last!.time])[0]
        let off = hypot(end.x - all.last!.x, end.y - all.last!.y)
        print("off by \(off) pixels at the end")
        XCTAssertLessThan(off, 60)
        XCTAssertTrue(fit.isRealistic(pictureSize: 1920))
    }

    /// Someone who taps Cancel should not have to wait for the slowest step.
    func testLinkingStopsWhenAsked() {
        struct Stop: Error {}
        let frames = (0..<50).map { [Candidate(x: 10 * Double($0), y: 100, area: 9)] }
        var last = 0.0
        XCTAssertThrowsError(try builder.build(frames, times: times(50)) { last = $0; if $0 > 0.5 { throw Stop() } })
        XCTAssertLessThan(last, 0.6)
    }

    func testSlowMotionLineNeverGoesBackInTimeWhenOnlyPartOfTheClipIsSlow() {
        var times = [0.0]
        for i in 1..<150 { times.append(times[i - 1] + (60..<90 ~= i ? 1.0 / 30 : 1.0 / 240)) }
        let points = (0..<200).map { FlightPoint(frame: 80 + $0, time: 0.1 + Double($0) / 480, x: 0, y: 0) }
        let shown = playable(points, slow: 8, times: times, fps: 100)
        XCTAssertEqual(shown.count, points.count)
        for (a, b) in zip(shown, shown.dropFirst()) {
            XCTAssertLessThan(a.time, b.time)
            XCTAssertLessThanOrEqual(a.frame, b.frame)
        }
    }

    func testAcceptsAClipThatStartsAfterTheHit() throws {
        let late = secondClipPoints.filter { $0.frame >= 44 }
        let start = 42.0 / 30
        let blind = try XCTUnwrap(FlightFit(late, width: 1080, height: 1920))
        let fit = try XCTUnwrap(FlightFit(late, width: 1080, height: 1920, clipStart: start))
        XCTAssertLessThan(fit.oddness, blind.oddness)
        XCTAssertTrue(fit.isRealistic(pictureSize: 1920))
    }

    /// A real low shot that dives. It is unusual, but it starts as big as a ball and fits exactly.
    func testAcceptsAnUnusualShotOnlyWhenItStartsAsBigAsABall() throws {
        let seen: [(Int, Double, Double, Double)] = [
            (177, 795.8, 1323.2, 6.1), (178, 807.0, 1151.5, 8.1), (179, 812.2, 1032.3, 7.5), (180, 816.5, 947.1, 6.9),
            (181, 817.5, 885.3, 6.3), (182, 818.3, 841.0, 5.6), (183, 817.5, 808.2, 4.9), (184, 816.6, 786.8, 5.1),
            (185, 814.6, 771.8, 4.2), (186, 812.0, 763.2, 4.1), (187, 810.0, 757.7, 2.5), (188, 805.7, 756.9, 2.7),
            (189, 802.6, 760.9, 3.5), (190, 799.0, 765.9, 3.0), (191, 794.1, 773.8, 3.6), (192, 791.6, 783.0, 3.5),
            (193, 786.7, 795.0, 3.5), (194, 783.3, 807.5, 3.6), (195, 778.4, 820.4, 3.4), (196, 774.1, 835.7, 3.0),
            (197, 769.5, 851.4, 2.3), (198, 765.0, 867.7, 2.8), (199, 759.9, 885.5, 2.6), (200, 755.1, 903.4, 2.5),
            (201, 750.2, 922.2, 2.8), (202, 745.9, 941.6, 2.5), (203, 741.5, 961.3, 2.1), (204, 737.3, 981.5, 2.1),
            (205, 731.9, 1001.5, 2.2), (206, 734.2, 1022.9, 1.7), (208, 727.5, 1063.3, 1.9)
        ]
        func fit(shrunk: Double) throws -> FlightFit {
            let points = seen.map { TrackPoint(frame: $0.0, time: Double($0.0) / 30, x: $0.1, y: $0.2, radius: $0.3 * shrunk) }
            return try XCTUnwrap(FlightFit(points, width: 1080, height: 1920))
        }
        XCTAssertTrue(try fit(shrunk: 1).isRealistic(pictureSize: 1920))
        XCTAssertFalse(try fit(shrunk: 0.2).isRealistic(pictureSize: 1920))
    }

    func testRestOfTheFlightJoinsTheTrackAndComesDown() throws {
        let track = Track(points: secondClipPoints, score: 1)
        let fit = try XCTUnwrap(FlightFit.best(for: track, tee: Tee(x: 692, y: 1654, diameter: 20), width: 1080, height: 1920))
        let rest = fit.rest(of: track, fps: 30)
        let first = try XCTUnwrap(rest.first), last = try XCTUnwrap(rest.last)
        XCTAssertEqual(first.frame, track.last.frame + 1)
        XCTAssertLessThan(hypot(first.x - track.last.x, first.y - track.last.y), 10)
        XCTAssertGreaterThan(last.y, 900)
    }

    func testStopsWhereTheBallReachesTheGrassInTheDistance() throws {
        let track = Track(points: secondClipPoints, score: 1)
        for tee in [Tee(x: 692, y: 1654, diameter: 20), nil] {
            let fit = try XCTUnwrap(FlightFit.best(for: track, tee: tee, width: 1080, height: 1920))
            let last = try XCTUnwrap(fit.rest(of: track, fps: 30, edge: { _ in 950 }).last)
            XCTAssertGreaterThan(last.y, 940)
            XCTAssertLessThan(last.y, 1000)
        }
    }

    func testDoesNotTakeTreetopsForTheEndOfTheGrass() throws {
        let fit = try XCTUnwrap(FlightFit.best(for: Track(points: secondClipPoints, score: 1), tee: Tee(x: 692, y: 1654, diameter: 20), width: 1080, height: 1920))
        XCTAssertEqual(fit.believable { _ in 950 }(870), 950)
        XCTAssertNil(fit.believable { _ in 300 }(870))
    }

    func testDropsTheMarkOnTheClubAndStartsAtTheBall() throws {
        let tee = Tee(x: 692, y: 1654, diameter: 20)
        let real = secondClipPoints
        let club = TrackPoint(frame: 38, time: 38.0 / 30, x: 661, y: 1647, radius: 3)
        let track = Track(points: [club] + real.filter { $0.frame > 38 }, score: 1)
        let fit = try XCTUnwrap(FlightFit.best(for: track, tee: tee, width: 1080, height: 1920))
        XCTAssertEqual(fit.withoutClubMarks(track).first.frame, 39)
        XCTAssertEqual(fit.strike(tee: tee).x, 692)
        XCTAssertEqual(fit.strike(tee: tee).time, 38.0 / 30, accuracy: 0.04)
    }

    func testBallThatSpeedsUpAgainOnTheWayDownIsStillABall() {
        XCTAssertTrue(Track(points: secondClipPoints, score: 1).looksLikeBall)
    }

    func testFollowsABallThatHangsAtTheTopAndFallsThenStopsWhenItIsGone() {
        let w = 600, h = 600, fps = 60.0
        var rng = Random(state: 3)
        func y(_ i: Int) -> Double { 80 + 0.02 * pow(Double(i) - 60, 2) }
        func x(_ i: Int) -> Double { 150 - 0.1 * Double(i) }
        let points = (0..<40).map { TrackPoint(frame: $0, time: Double($0) / fps, x: x($0), y: y($0), radius: 1) }
        let track = Track(points: points, score: 1)
        var follower = Follower(track: track, clipWidth: w, clipHeight: h, fps: fps)
        for i in 0..<170 {
            var patch = [UInt8](repeating: 0, count: follower.width * follower.height)
            for k in patch.indices { patch[k] = UInt8(max(0, min(255, 100 + 2 * rng.gauss()))) }
            if i < 130 { for dy in 0..<2 { for dx in 0..<2 {
                patch[(Int(y(i).rounded()) + dy - follower.y0) * follower.width + Int(x(i).rounded()) + dx - follower.x0] = 150
            } } }
            follower.add(patch, time: Double(i) / fps)
        }
        let found = follower.follow(track)
        XCTAssertGreaterThanOrEqual(found.last.frame, 126)
        XCTAssertLessThanOrEqual(found.last.frame, 132)
        for p in found.points where p.frame >= 40 && p.frame < 130 {
            XCTAssertLessThan(hypot(p.x - x(p.frame) - 0.5, p.y - y(p.frame) - 0.5), 2.5)
        }
        XCTAssertGreaterThan(found.points.count, 115)
    }

    /// A smooth field below darker, rougher trees and a sky, with its far edge sloping from 420 to 460.
    private func field(person: ClosedRange<Int>? = nil) -> (rgb: [UInt8], person: [UInt8]) {
        let w = 540, h = 960
        var rng = Random(state: 9), rgb = [UInt8](repeating: 0, count: w * h * 3), mask = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let edge = 420 + 40 * Double(x) / Double(w), n = rng.gauss()
            var c = Double(y) > edge ? [96 + 3 * n, 140 + 3 * n, 62 + 3 * n]
                : Double(y) > edge - 90 ? [34 + 14 * n, 48 + 14 * n, 26 + 14 * n] : [140 + n, 185 + n, 235 + n]
            if let person, person.contains(x), y > 380 { c = [220, 220, 230]; mask[y * w + x] = 255 }
            for k in 0..<3 { rgb[3 * (y * w + x) + k] = UInt8(max(0, min(255, c[k]))) }
        } }
        return (rgb, mask)
    }

    func testFindsTheFarEdgeOfTheGrass() {
        for person in [nil, 200...290] {
            let f = field(person: person)
            let top = groundTop(rgb: f.rgb, width: 540, height: 960, person: f.person)
            XCTAssertEqual(top.count, 540)
            for x in [60, 150, 330, 480] { XCTAssertEqual(top[x], 420 + 40 * Double(x) / 540, accuracy: 14, "column \(x)") }
        }
    }

    func testHasNoAnswerWithoutGrass() {
        for value: UInt8 in [0, 128, 255] {
            let top = groundTop(rgb: [UInt8](repeating: value, count: 300 * 400 * 3), width: 300, height: 400, person: [UInt8](repeating: 0, count: 300 * 400))
            XCTAssertTrue(top.allSatisfy(\.isNaN))
        }
        XCTAssertNil(GroundEdge().edge(at: 10))
    }
}
