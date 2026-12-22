import AVFoundation

public struct SynthOptions {
    public var width = 1920, height = 1080
    public var fps = 60.0
    public var shutter = 1.0 / 1000
    public var seconds = 3.0
    public var trees = false
    public var shake = false
    public var ball = true
    public var seed: UInt64 = 1
    public init() {}
}

public struct TruthPoint: Codable {
    public var frame: Int
    public var time, x, y, radius, distance: Double
}

struct Random {
    var state: UInt64
    mutating func unit() -> Double {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Double((state >> 22) ^ state >> 40 & 0xFFFFF) / Double(UInt64(1) << 42)
    }
    mutating func gauss() -> Double {
        (-2 * log(max(unit(), 1e-12))).squareRoot() * cos(2 * .pi * unit())
    }
}

/// Position of a golf ball over time: gravity, air drag and backspin lift, with
/// round textbook coefficients. It only has to look right, not be a launch monitor.
struct Flight {
    static let step = 0.0005
    var positions: [SIMD3<Double>] = []

    init(speed: Double, launch: Double, side: Double, rpm: Double, start: SIMD3<Double>, seconds: Double) {
        let a = launch * .pi / 180, b = side * .pi / 180
        var p = start
        var v = SIMD3(sin(b) * cos(a), sin(a), cos(b) * cos(a)) * speed
        var spin = rpm * 2 * .pi / 60
        for _ in 0...Int(seconds / Self.step) {
            positions.append(p)
            let s = max((v * v).sum().squareRoot(), 0.1)
            let ratio = spin * 0.02135 / s
            let k = 0.5 * 1.2 * 0.001432 / 0.0459 * s
            let flat = v.x * v.x + v.z * v.z
            let up = SIMD3<Double>(-v.x * v.y, flat, -v.z * v.y) / max(s * flat.squareRoot(), 0.1)
            let drag: Double = -k * (0.21 + 0.2 * ratio)
            let lift: Double = k * s * min(0.28, 1.3 * ratio)
            var force = v * drag
            force += up * lift
            force.y -= 9.81
            v += force * Self.step
            p += v * Self.step
            spin *= 1 - 0.04 * Self.step
            if p.y < 0.02 { p.y = 0.02; v *= 0.99; v.y = 0 }
        }
    }
    func at(_ t: Double) -> SIMD3<Double> { positions[min(max(0, Int(t / Self.step)), positions.count - 1)] }
}

struct Camera {
    let focal, cx, cy: Double
    let pitch = 7.0 * Double.pi / 180
    let height = 1.2
    func project(_ p: SIMD3<Double>) -> (x: Double, y: Double, scale: Double) {
        let y = p.y - height
        let depth = max(0.2, p.z * cos(pitch) + y * sin(pitch))
        let rise = y * cos(pitch) - p.z * sin(pitch)
        return (cx + focal * p.x / depth, cy - focal * rise / depth, focal / depth)
    }
    var horizon: Double { cy + focal * tan(pitch) }
}

public func synthesize(to url: URL, _ o: SynthOptions) async throws -> [TruthPoint] {
    let w = o.width, h = o.height, pad = 16
    let pw = w + 2 * pad, ph = h + 2 * pad
    var rng = Random(state: o.seed &* 7919 &+ 17)
    let camera = Camera(focal: 1450, cx: Double(w) / 2, cy: Double(h) / 2)
    let tee = SIMD3(0.15, 0.03, 4.0)
    let impact = 1.0
    let flight = Flight(speed: 58 + 8 * rng.unit(), launch: 13 + 4 * rng.unit(), side: -2 + 4 * rng.unit(),
                        rpm: 3500, start: tee, seconds: o.seconds)

    let horizon = camera.horizon + Double(pad)
    let treeTop = o.trees ? horizon - 0.62 * horizon : horizon - 45
    var texture = [Float](repeating: 0, count: pw * ph)
    for cell in [3, 9, 27] {
        let gw = pw / cell + 2, gh = ph / cell + 2
        let grid = (0..<(gw * gh)).map { _ in Float(rng.unit() - 0.5) }
        for y in 0..<ph {
            let fy = Float(y) / Float(cell), iy = Int(fy), ty = fy - Float(iy)
            for x in 0..<pw {
                let fx = Float(x) / Float(cell), ix = Int(fx), tx = fx - Float(ix)
                let g = iy * gw + ix
                texture[y * pw + x] += (grid[g] * (1 - tx) + grid[g + 1] * tx) * (1 - ty)
                    + (grid[g + gw] * (1 - tx) + grid[g + gw + 1] * tx) * ty
            }
        }
    }
    var scene = [Float](repeating: 0, count: pw * ph)
    var kind = [UInt8](repeating: 0, count: pw * ph)
    for y in 0..<ph {
        for x in 0..<pw {
            let i = y * pw + x
            let edge = treeTop + 30 * sin(Double(x) / 90) + 18 * sin(Double(x) / 37) + Double(texture[i]) * 25
            if Double(y) > horizon { scene[i] = 105 + texture[i] * 22; kind[i] = 2 }
            else if Double(y) > edge { scene[i] = 62 + texture[i] * 55; kind[i] = 1 }
            else { scene[i] = 205 - Float(y) / Float(ph) * 25 + texture[i] * 4 }
        }
    }
    let noise = (0..<(1 << 20)).map { _ in Float(rng.gauss() * 2.4) }

    let turned = h > w
    let format = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    let storedW = turned ? h : w, storedH = turned ? w : h
    let transform = turned ? CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(storedH), ty: 0) : .identity
    let writer = try MovieWriter(url: url, width: storedW, height: storedH, format: format, bitRate: 24_000_000, transform: transform)
    let pool = try makePool(storedW, storedH, format)
    var luma = [Float](repeating: 0, count: w * h)
    var truth: [TruthPoint] = []

    func disc(_ x: Double, _ y: Double, _ r: Double, _ value: Float, _ alpha: Double, _ cover: inout [Int: Double]) {
        let reach = Int(r + 2)
        let shown = max(r, 0.6)
        let dim = r < 0.6 ? (r * r) / 0.36 : 1
        for py in (Int(y) - reach)...(Int(y) + reach) where py >= 0 && py < h {
            for px in (Int(x) - reach)...(Int(x) + reach) where px >= 0 && px < w {
                let c = min(1, max(0, shown + 0.5 - hypot(Double(px) - x, Double(py) - y))) * alpha * dim
                if c > 0 { cover[py * w + px, default: 0] += c }
            }
        }
    }
    func blend(_ cover: [Int: Double], _ value: Float) {
        for (i, c) in cover { let a = Float(min(1, c)); luma[i] = luma[i] * (1 - a) + value * a }
    }
    func shakeAt(_ t: Double) -> (Double, Double) {
        guard o.shake else { return (0, 0) }
        return (3.2 * sin(2 * .pi * 1.7 * t) + 1.3 * sin(2 * .pi * 5.3 * t + 1),
                2.6 * sin(2 * .pi * 2.1 * t + 2) + 1.1 * sin(2 * .pi * 6.1 * t))
    }

    for f in 0..<Int(o.seconds * o.fps) {
        let t = Double(f) / o.fps
        let (sx, sy) = shakeAt(t)
        let bx = Double(pad) - sx, by = Double(pad) - sy
        let ix = Int(floor(bx)), iy = Int(floor(by))
        let tx = Float(bx - floor(bx)), ty = Float(by - floor(by))
        let sway = (0..<w).map { x in
            Float(1.6 * sin(2 * .pi * 0.9 * t + Double(x) / 55) + 0.7 * sin(2 * .pi * 2.3 * t + Double(x) / 21))
        }
        scene.withUnsafeBufferPointer { s in
            kind.withUnsafeBufferPointer { k in
                for y in 0..<h {
                    let row = (y + iy) * pw + ix
                    for x in 0..<w {
                        var i = row + x
                        var fx = tx
                        if k[i] == 1 { let m = tx + sway[x]; let d = m.rounded(.down); i += Int(d); fx = m - d }
                        let top = s[i] * (1 - fx) + s[i + 1] * fx
                        let low = s[i + pw] * (1 - fx) + s[i + pw + 1] * fx
                        luma[y * w + x] = top * (1 - ty) + low * ty
                    }
                }
            }
        }

        var body: [Int: Double] = [:]
        for (px, py, r) in [(-0.62, 1.55, 0.12), (-0.62, 1.2, 0.2), (-0.62, 0.95, 0.18), (-0.62, 0.6, 0.13), (-0.6, 0.25, 0.1)] {
            let lean = 0.03 * sin(2 * .pi * 0.8 * t)
            let q = camera.project(SIMD3(px + lean, py, 4))
            disc(q.x + sx, q.y + sy, r * q.scale, 45, 1, &body)
        }
        blend(body, 45)

        let steps = 24
        var club: [Int: Double] = [:]
        for s in 0..<steps {
            let ts = t + (Double(s) / Double(steps) - 0.5) * o.shutter
            let u = ts - impact
            let angle = u < -0.25 ? -3.4 : u < 0 ? -3.4 * pow(-u / 0.25, 1.6) : min(3.3, 14 * u)
            let centre = SIMD3(-0.55, 1.1, 4.0)
            let down = SIMD3(0.7, -1.07, 0.0) / 1.2786
            let arm = down * cos(angle) + SIMD3(0, 0, 1) * sin(angle)
            for k in 0...26 {
                let q = camera.project(centre + arm * (0.45 + 0.83 * Double(k) / 26))
                disc(q.x + sx, q.y + sy, (k == 26 ? 0.035 : 0.007) * q.scale, 180, (k == 26 ? 1 : 0.6) / Double(steps), &club)
            }
        }
        blend(club, 180)

        var bird: [Int: Double] = [:]
        disc(200 + 95 * t + sx, 0.12 * Double(h) + 14 * sin(2 * t) + sy, 2.6 + 1.2 * sin(2 * .pi * 4 * t), 70, 0.9, &bird)
        blend(bird, 70)

        if o.ball {
            let q = camera.project(flight.at(t - impact))
            let a = camera.project(flight.at(t - impact - o.shutter / 2)), b = camera.project(flight.at(t - impact + o.shutter / 2))
            let count = min(96, max(1, Int(hypot(b.x - a.x, b.y - a.y) * 2)))
            var ball: [Int: Double] = [:]
            for s in 0..<count {
                let m = count == 1 ? q : camera.project(flight.at(t - impact + ((Double(s) + 0.5) / Double(count) - 0.5) * o.shutter))
                disc(m.x + sx, m.y + sy, 0.02135 * m.scale, 242, 1 / Double(count), &ball)
            }
            blend(ball, 242)
            let x = q.x + sx, y = q.y + sy
            if t > impact, x >= 0, y >= 0, x < Double(w), y < Double(h) {
                truth.append(TruthPoint(frame: f, time: t, x: x, y: y, radius: 0.02135 * q.scale, distance: flight.at(t - impact).z))
            }
        }

        let buffer = try takeBuffer(pool)
        CVPixelBufferLockBaseAddress(buffer, [])
        let yPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let cPlane = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
        let cStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        luma.withUnsafeBufferPointer { l in
            noise.withUnsafeBufferPointer { n in
                for y in 0..<storedH {
                    let shift = Int(rng.unit() * Double(1 << 20))
                    for x in 0..<storedW {
                        let value = turned ? l[x * w + (w - 1 - y)] : l[y * w + x]
                        yPlane[y * yStride + x] = UInt8(max(0, min(255, value + n[(shift + x) & 0xFFFFF])))
                    }
                }
            }
        }
        for y in 0..<(storedH / 2) {
            for x in 0..<(storedW / 2) {
                let ux = turned ? w - 1 - 2 * y : 2 * x, uy = turned ? 2 * x : 2 * y
                let k = kind[(uy + pad) * pw + ux + pad]
                cPlane[y * cStride + 2 * x] = k == 0 ? 142 : 108
                cPlane[y * cStride + 2 * x + 1] = k == 0 ? 116 : 114
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        try writer.append(buffer, at: CMTime(value: CMTimeValue((t * 60000).rounded()), timescale: 60000))
    }
    try await writer.finish()
    try JSONEncoder().encode(truth).write(to: truthURL(for: url))
    return truth
}

public func truthURL(for clip: URL) -> URL { clip.deletingPathExtension().appendingPathExtension("truth.json") }
