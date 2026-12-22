import Foundation

/// Finds, for every picture column, the y of the far (top) edge of the golf ground, or `.nan` when unsure.
///
/// The picture is reduced to small cells. Each cell gets a ground score from two sources:
/// what this picture's own ground and background look like (learned, then relearned from the last answer), and
/// how far ground differs from trees, water and sky in general (relative to the ground near the camera).
/// The edge is the left-to-right path with the most ground below it, the least above it and a clear step on it.
func groundTopByColor(rgb: [UInt8], width: Int, height: Int, person: [UInt8]) -> [Double] {
    let unsure = [Double](repeating: .nan, count: width)
    let cell = max(1, Int((Double(max(width, height)) / 240).rounded()))
    guard width / cell >= 40, height / cell >= 40 else { return unsure }
    let cells = GroundCells(rgb: rgb, width: width, height: height, person: person, cell: cell)
    guard let look = GroundLook(cells) else { return unsure }
    let edge = ColorEdge(cells, look).find()
    return (0..<width).map { edge[min(cells.cols - 1, $0 / cell)] * Double(cell) }
}

private func clamp(_ v: Double, _ low: Double, _ high: Double) -> Double { max(low, min(high, v)) }

/// Lab colour and texture of every cell, and whether it is free of people.
private struct GroundCells {
    let cols: Int, rows: Int
    var light: [Double], green: [Double], yellow: [Double], rough: [Double], free: [Bool]
    var count: Int { cols * rows }

    init(rgb: [UInt8], width: Int, height: Int, person: [UInt8], cell: Int) {
        let cols = width / cell, rows = height / cell, n = cols * rows
        var light = [Double](repeating: 0, count: n), green = light, yellow = light, rough = light, spread = light
        var clear = [Bool](repeating: true, count: n), free = clear
        let linear = (0...255).map { v -> Double in
            let c = Double(v) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        func curve(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
        for r in 0..<rows { for c in 0..<cols {
            var red = 0.0, grn = 0.0, blu = 0.0, sum = 0.0, squares = 0.0
            let i = r * cols + c
            for y in (r * cell)..<((r + 1) * cell) { for x in (c * cell)..<((c + 1) * cell) {
                let p = y * width + x
                let v0 = Int(rgb[3 * p]), v1 = Int(rgb[3 * p + 1]), v2 = Int(rgb[3 * p + 2])
                red += linear[v0]; grn += linear[v1]; blu += linear[v2]
                let grey = 0.3 * Double(v0) + 0.59 * Double(v1) + 0.11 * Double(v2)
                sum += grey; squares += grey * grey
                if person[p] > 0 { clear[i] = false }
            } }
            let k = Double(cell * cell)
            red /= k; grn /= k; blu /= k
            let x = curve((0.4124 * red + 0.3576 * grn + 0.1805 * blu) / 0.9505)
            let y = curve(0.2126 * red + 0.7152 * grn + 0.0722 * blu)
            let z = curve((0.0193 * red + 0.1192 * grn + 0.9505 * blu) / 1.089)
            light[i] = 116 * y - 16; green[i] = 500 * (x - y); yellow[i] = 200 * (y - z)
            spread[i] = max(0, squares / k - sum / k * sum / k)
        } }
        // Roughness: how much the light varies inside and between the cells around this one.
        for r in 0..<rows { for c in 0..<cols {
            var inside = 0.0, sum = 0.0, squares = 0.0, k = 0.0
            let i = r * cols + c
            for y in max(0, r - 1)...min(rows - 1, r + 1) { for x in max(0, c - 2)...min(cols - 1, c + 2) {
                let j = y * cols + x
                if !clear[j] { free[i] = false }
                inside += spread[j]; sum += light[j]; squares += light[j] * light[j]; k += 1
            } }
            rough[i] = (inside / k).squareRoot() / 2.55 + max(0, squares / k - sum / k * sum / k).squareRoot()
        } }
        (self.cols, self.rows, self.light, self.green, self.yellow, self.rough, self.free) = (cols, rows, light, green, yellow, rough, free)
    }
}

/// The picture's palette, and the part of the ground score that does not depend on the edge.
private struct GroundLook {
    static let colours = 48
    var points: [SIMD4<Double>], colour: [Int], near: [[Double]], general: [Double]

    init?(_ cells: GroundCells) {
        let n = cells.count
        let points = (0..<n).map {
            SIMD4(cells.light[$0] / 8, cells.green[$0] / 5, cells.yellow[$0] / 6, min(25, cells.rough[$0]) / 4)
        }
        let sample = stride(from: 0, to: n, by: 7).filter { cells.free[$0] }
        let low = (cells.rows * 7 / 10 * cells.cols..<n).filter { cells.free[$0] }
        guard sample.count >= 4 * Self.colours, low.count >= n / 50 else { return nil }

        // Palette: spread the starting colours out, then settle them on the picture (k-means).
        func distance(_ a: SIMD4<Double>, _ b: SIMD4<Double>) -> Double { let d = a - b; return (d * d).sum() }
        var centres = [points[sample.last!]]
        var gap = sample.map { distance(points[$0], centres[0]) }
        while centres.count < Self.colours {
            centres.append(points[sample[gap.indices.max { gap[$0] < gap[$1] }!]])
            for k in gap.indices { gap[k] = min(gap[k], distance(points[sample[k]], centres.last!)) }
        }
        func nearest(_ p: SIMD4<Double>) -> Int {
            var best = 0, least = Double.infinity
            for k in centres.indices { let d = distance(p, centres[k]); if d < least { least = d; best = k } }
            return best
        }
        for _ in 0..<5 {
            var sum = [SIMD4<Double>](repeating: .zero, count: Self.colours), k = [Double](repeating: 0, count: Self.colours)
            for i in sample { let c = nearest(points[i]); sum[c] += points[i]; k[c] += 1 }
            for c in centres.indices where k[c] > 0 { centres[c] = sum[c] / k[c] }
        }

        // Far ground is about as light and yellow as near ground, and smooth. Trees are darker and rougher;
        // sky, water and distant hills are bluer. This holds for green, dry and frosty grass alike.
        let nearLight = low.map { cells.light[$0] }.sorted()[low.count / 2]
        let nearYellow = low.map { cells.yellow[$0] }.sorted()[low.count / 2]
        general = (0..<n).map { i in
            let light = clamp((cells.light[i] - 0.8 * nearLight) / 8, -1, 1)
            let yellow = clamp((cells.yellow[i] - 0.7 * nearYellow) / 6, -3, 1)
            let rough = clamp((60 * cells.rough[i] / (cells.light[i] + 15) - 8) / 4, -1, 1)
            return 0.25 * light + 0.5 * yellow - 0.75 * rough
        }
        near = centres.map { a in centres.map { exp(-distance(a, $0) / 2) } }
        colour = points.map(nearest)
        self.points = points
    }
}

private struct ColorEdge {
    let cells: GroundCells, look: GroundLook
    let cols: Int, rows: Int, tall: Double

    init(_ cells: GroundCells, _ look: GroundLook) {
        self.cells = cells; self.look = look; cols = cells.cols; rows = cells.rows; tall = Double(cells.rows)
    }

    /// Edge row per cell column, `.nan` when unsure.
    func find() -> [Double] {
        let step = steps(), rounds = 7
        var score = scores(cut: nil), found = path(score, step, line: nil)
        for _ in 2..<rounds { score = scores(cut: found.cut); found = path(score, step, line: nil) }
        // The far edge is close to straight, so the last round charges for leaving the line most columns agree on.
        score = scores(cut: found.cut)
        found = path(score, step, line: line(through: found.cut))
        return checked(found.cut, found.margin, score)
    }

    /// Ground score per cell: positive for ground, 0 for people.
    /// The near and far thirds teach the first round, the cells around the last edge teach the later ones.
    func scores(cut: [Int]?) -> [Double] {
        var ground = [Double](repeating: 1e-9, count: GroundLook.colours), other = ground
        for r in 0..<rows { for c in 0..<cols where cells.free[r * cols + c] {
            let k = look.colour[r * cols + c]
            if let cut {
                let d = Double(r - cut[c]), weight = exp(-abs(d) / (0.2 * tall)) + 0.05
                if d >= 0 { ground[k] += weight } else { other[k] += weight }
            } else if r > rows * 3 / 4 { ground[k] += 1 } else if r < rows / 8 { other[k] += 1 }
        } }
        let groundSum = ground.reduce(0, +), otherSum = other.reduce(0, +)
        // A colour seen in neither place counts slightly against ground in the first round.
        let rare = 0.01, unseen = cut == nil ? 2 * rare : rare
        let learned = look.near.map { near -> Double in
            var g = 0.0, o = 0.0
            for k in near.indices { g += near[k] * ground[k]; o += near[k] * other[k] }
            return clamp(log((g / groundSum + rare) / (o / otherSum + unseen)), -2, 2)
        }
        return (0..<cells.count).map { cells.free[$0] ? learned[look.colour[$0]] + look.general[$0] : 0 }
    }

    /// How much the look changes between the strips just above and just below each cell's top.
    func steps() -> [Double] {
        var out = [Double](repeating: 0, count: cells.count)
        let strip = max(1, rows / 60)
        for r in strip...(rows - strip) { for c in 0..<cols {
            var d = SIMD4<Double>.zero, free = true
            for k in 0..<strip {
                let a = (r - 1 - k) * cols + c, b = (r + k) * cols + c
                free = free && cells.free[a] && cells.free[b]
                d += look.points[b] - look.points[a]
            }
            if free { out[r * cols + c] = min(3, (d * d).sum().squareRoot() / Double(strip)) }
        } }
        return out
    }

    /// Best path, and per column how much better it is than any path crossing that column elsewhere.
    func path(_ score: [Double], _ step: [Double], line: (start: Double, slope: Double)?) -> (cut: [Int], margin: [Double]) {
        let scale = 60 / tall, bend = 1.5 * scale, reach = max(2, rows / 40)
        var value = [Double](repeating: 0, count: cells.count)
        for c in 0..<cols {
            var below = 0.0
            for r in stride(from: rows - 1, through: 0, by: -1) {
                let i = r * cols + c
                below += score[i] * scale
                value[i] = below + step[i]
                if let line {
                    let away = abs(Double(r) - line.start - line.slope * Double(c)) / tall
                    value[i] -= 200 * clamp(away - 0.02, 0, 0.2)
                }
            }
        }
        func sweep(_ order: [Int]) -> [Double] {
            var best = [Double](repeating: 0, count: cells.count), last = [Double](repeating: 0, count: rows)
            for c in order {
                for r in 0..<rows {
                    var m = -Double.infinity
                    for q in max(0, r - reach)...min(rows - 1, r + reach) { m = max(m, last[q] - bend * Double(abs(q - r))) }
                    best[r * cols + c] = m
                }
                for r in 0..<rows { last[r] = best[r * cols + c] + value[r * cols + c] }
            }
            return best
        }
        let left = sweep(Array(0..<cols)), right = sweep((0..<cols).reversed())
        var cut = [Int](repeating: 0, count: cols), margin = [Double](repeating: 0, count: cols)
        for c in 0..<cols {
            let total = (0..<rows).map { left[$0 * cols + c] + right[$0 * cols + c] + value[$0 * cols + c] }
            let best = total.indices.max { total[$0] < total[$1] }!
            cut[c] = best
            margin[c] = total[best] - total.indices.filter { abs($0 - best) > rows * 3 / 100 }.map { total[$0] }.max()!
        }
        return (cut, margin)
    }

    /// The straight line that most columns lie close to.
    func line(through cut: [Int]) -> (start: Double, slope: Double) {
        var best = (start: 0.0, slope: 0.0), most = -1.0
        for i in stride(from: 0, to: cols, by: 5) { for j in stride(from: i + cols / 4, to: cols, by: 5) {
            let slope = Double(cut[j] - cut[i]) / Double(j - i), start = Double(cut[i]) - slope * Double(i)
            var agree = 0.0
            for c in stride(from: 0, to: cols, by: 3) {
                let e = (Double(cut[c]) - start - slope * Double(c)) / (0.025 * tall)
                agree += max(0, 1 - e * e)
            }
            if agree > most { most = agree; best = (start, slope) }
        } }
        return best
    }

    /// Drops the columns with weak evidence, then bridges people when both sides agree.
    func checked(_ cut: [Int], _ margin: [Double], _ score: [Double]) -> [Double] {
        let strip = max(2, rows / 50)
        func mean(_ c: Int, _ range: Range<Int>) -> Double {
            range.reduce(0) { $0 + min(1.5, score[$1 * cols + c]) } / Double(max(1, range.count))
        }
        let odd = (0..<cols).map { c -> Bool in
            let below = mean(c, cut[c]..<min(rows, cut[c] + 2 * strip))
            let tops = stride(from: cut[c] - 2 * strip, through: max(0, cut[c] - rows / 5), by: -1)
            return below < 0 || tops.contains { mean(c, $0..<($0 + strip)) > 1.2 }
        }
        let hidden = (0..<cols).map { c in
            (max(0, cut[c] - strip)...min(rows - 1, cut[c] + strip)).contains { !cells.free[$0 * cols + c] }
        }
        let side = max(1, cols / 25)
        var out = (0..<cols).map { c -> Double in
            let around = max(0, c - side)...min(cols - 1, c + side)
            let outside = Double(cut[c]) < 0.05 * tall || Double(cut[c]) > 0.8 * tall
            let weak = margin[c] < 5 || outside || 2 * around.filter { odd[$0] }.count > around.count
            return weak || hidden[c] ? .nan : Double(cut[c])
        }
        var c = 0
        while c < cols {
            guard out[c].isNaN else { c += 1; continue }
            let end = (c..<cols).first { !out[$0].isNaN } ?? cols
            let covered = (c..<end).filter { hidden[$0] }.count
            // Sides within 3% of the height keep the bridge within about 1.5% of either.
            if c > 0, end < cols, 2 * covered > end - c, abs(out[end] - out[c - 1]) < 0.03 * tall {
                let a = out[c - 1], slope = (out[end] - a) / Double(end - c + 1)
                for k in c..<end { out[k] = a + slope * Double(k - c + 1) }
            }
            c = end
        }
        return out
    }
}
