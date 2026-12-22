import Accelerate
import Foundation

/// Finds the far (top) edge of the golf ground in every picture column.
///
/// 1. The picture is reduced to square cells, `GroundGrid.rows` to the picture height.
/// 2. For each cell a small learned linear model compares what lies above it with what lies
///    below it (brightness, colour, texture) and scores "the ground ends here".
/// 3. A forward-backward pass over neighbouring columns turns the scores into probabilities
///    for a mostly continuous line. Columns without a clear winner stay `.nan`.
func groundTopByShape(rgb: [UInt8], width: Int, height: Int, person: [UInt8]) -> [Double] {
    guard width > 7, height >= GroundGrid.rows, rgb.count >= width * height * 3, person.count >= width * height else {
        return [Double](repeating: .nan, count: width)
    }
    let grid = GroundGrid(rgb: rgb, width: width, height: height, person: person)
    return groundLine(grid: grid, scores: groundNet.scores(grid), width: width, height: height)
}

/// Cell averages of the picture, kept as summed-area tables so any window mean is four lookups.
struct GroundGrid {
    static let rows = 160
    static let channels = 7
    static let features = 53
    static let firstRow = 8, lastRow = 146

    let columns: Int
    let cell: Double
    private(set) var hidden: [Bool]
    private var sums: [Double]
    private var reference = [Float](repeating: 0, count: 3)

    init(rgb: [UInt8], width: Int, height: Int, person: [UInt8]) {
        let rows = Self.rows, channels = Self.channels
        cell = Double(height) / Double(rows)
        columns = max(1, Int(Double(width) / cell))
        hidden = [Bool](repeating: false, count: columns * rows)
        var values = [Float](repeating: 0, count: columns * rows * channels)
        for row in 0..<rows {
            let y0 = Int(Double(row) * cell), y1 = max(y0 + 1, Int(Double(row + 1) * cell))
            for column in 0..<columns {
                let x0 = Int(Double(column) * cell), x1 = max(x0 + 1, Int(Double(column + 1) * cell))
                var red = 0, green = 0, blue = 0, across = 0, down = 0, people = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let p = y * width + x, i = p * 3
                        let right = x + 1 < width ? i + 3 : i, below = y + 1 < height ? i + width * 3 : i
                        red += Int(rgb[i]); green += Int(rgb[i + 1]); blue += Int(rgb[i + 2])
                        across += abs(Int(rgb[right + 1]) - Int(rgb[i + 1]))
                        down += abs(Int(rgb[below + 1]) - Int(rgb[i + 1]))
                        if person[p] > 127 { people += 1 }
                    }
                }
                let count = Float((y1 - y0) * (x1 - x0)), at = row * columns + column
                let r = Float(red) / count, g = Float(green) / count, b = Float(blue) / count
                let sum = r + g + b, light = sum / 765
                hidden[at] = people > 0
                values[at * channels] = light
                values[at * channels + 1] = (2 * g - r - b) / (sum + 60)
                values[at * channels + 2] = (b - r) / (sum + 60)
                values[at * channels + 3] = log(0.01 + Float(across) / count / (sum / 3 + 20))
                values[at * channels + 4] = log(0.01 + Float(down) / count / (sum / 3 + 20))
                values[at * channels + 5] = light * light
                values[at * channels + 6] = 1
            }
        }
        let stride = columns + 1
        sums = [Double](repeating: 0, count: stride * (rows + 1) * channels)
        for row in 0..<rows {
            for column in 0..<columns {
                let at = row * columns + column, seen = !hidden[at]
                let to = ((row + 1) * stride + column + 1) * channels
                for k in 0..<channels {
                    sums[to + k] = (seen ? Double(values[at * channels + k]) : 0)
                        + sums[to + k - channels] + sums[to + k - stride * channels] - sums[to + k - (stride + 1) * channels]
                }
            }
        }
        var mean = [Float](repeating: 0, count: channels)
        window(rows: rows * 3 / 4, rows, columns: 0, columns, into: &mean)
        reference = Array(mean[0..<3])
    }

    /// Means over the visible cells of a window; the last channel is the visible share.
    private func window(rows top: Int, _ bottom: Int, columns left: Int, _ right: Int, into mean: inout [Float]) {
        let y0 = min(max(0, top), Self.rows), y1 = min(max(0, bottom), Self.rows)
        let x0 = max(0, left), x1 = min(columns, right)
        let stride = columns + 1, n = Self.channels
        let a = (y0 * stride + x0) * n, b = (y0 * stride + x1) * n, c = (y1 * stride + x0) * n, d = (y1 * stride + x1) * n
        let count = sums[d + 6] - sums[b + 6] - sums[c + 6] + sums[a + 6]
        let scale = count > 0 ? 1 / count : 0
        for k in 0..<6 { mean[k] = Float((sums[d + k] - sums[b + k] - sums[c + k] + sums[a + k]) * scale) }
        mean[6] = Float(count) / Float(max(1, (y1 - y0) * (x1 - x0)))
    }

    /// Rows measured from the candidate edge (negative is above) and half width, in cells.
    private static let windows: [(Int, Int, Int)] = [
        (-4, 0, 2), (0, 4, 2), (-13, -4, 5), (4, 13, 5), (-40, -13, 9), (13, 40, 9),
    ]

    /// Describes the candidate "ground starts at `row`". False when a person hides that place.
    func describe(row: Int, column: Int, into out: inout [Float]) -> Bool {
        var mean = [Float](repeating: 0, count: Self.channels), other = mean
        var n = 0
        for (index, w) in Self.windows.enumerated() {
            window(rows: row + w.0, row + w.1, columns: column - w.2, column + w.2 + 1, into: &mean)
            if mean[6] < (index < 2 ? 0.5 : 0.05) {
                if index < 2 { return false }
                for k in 0..<6 { out[n + k] = out[n + k - 12] }
                n += 6
                continue
            }
            for k in 0..<5 { out[n + k] = mean[k] }
            out[n + 5] = log(0.01 + max(0, mean[5] - mean[0] * mean[0]).squareRoot())
            n += 6
        }
        window(rows: row - 1, row, columns: column - 2, column + 3, into: &mean)
        window(rows: row, row + 1, columns: column - 2, column + 3, into: &other)
        for k in 0..<5 { out[n + k] = mean[6] > 0 && other[6] > 0 ? abs(mean[k] - other[k]) : 0 }
        n += 5
        for base in [0, 6, 12, 24] {
            for k in 0..<3 { out[n + k] = abs(out[base + k] - reference[k]) }
            n += 3
        }
        return true
    }
}

/// A weighted sum of the features. Only differences within a column matter, so there is no offset.
struct GroundNet {
    var weights: [Float]

    func score(_ x: [Float]) -> Float { vDSP.dot(weights, x) }

    /// Scores by column, then row; `.nan` where a person hides the place.
    func scores(_ grid: GroundGrid) -> [Float] {
        var result = [Float](repeating: .nan, count: grid.columns * GroundGrid.rows)
        var x = [Float](repeating: 0, count: GroundGrid.features)
        for column in 0..<grid.columns {
            for row in GroundGrid.firstRow..<GroundGrid.lastRow where grid.describe(row: row, column: column, into: &x) {
                result[column * GroundGrid.rows + row] = score(x)
            }
        }
        return result
    }
}

/// Smoothness of the line, strength of the evidence, and how sure a column must be.
struct GroundLineSettings {
    var step = 2.0          // cost of moving one row between neighbouring columns
    var jump = 0.0005       // chance factor of a sudden break, such as a tree in front of the grass
    var trust = 0.25        // neighbouring columns share evidence, so each counts for less than one
    var hiddenMargin = 2.0  // a hidden place scores this much below a typical best place
    var tolerance = 2       // rows either side counted as the same answer (1.5% of the height)
    var sure = 0.8          // least probability within the tolerance
    var gapRise = 0.04      // both sides of a person must agree within this share of the height
    var breakStep = 0.1     // the ground does not step by more than this share of the height
}

/// Turns the scores into one y per picture column, in pixels.
func groundLine(grid: GroundGrid, scores: [Float], width: Int, height: Int, settings s: GroundLineSettings = .init()) -> [Double] {
    let rows = GroundGrid.rows, columns = grid.columns
    let first = GroundGrid.firstRow, last = GroundGrid.lastRow
    let nothing = [Double](repeating: .nan, count: width)

    var best = [Float](repeating: -.infinity, count: columns)
    for c in 0..<columns { for r in first..<last where !scores[c * rows + r].isNaN { best[c] = max(best[c], scores[c * rows + r]) } }
    let open = best.filter { $0.isFinite }.sorted()
    guard !open.isEmpty else { return nothing }
    let covered = Double(open[open.count / 2]) - s.hiddenMargin

    var local = [Double](repeating: 0, count: columns * rows)
    for c in 0..<columns {
        let top = max(covered, Double(best[c]))
        for r in first..<last {
            let value = scores[c * rows + r]
            local[c * rows + r] = exp(s.trust * ((value.isNaN ? covered : Double(value)) - top))
        }
    }
    let kernel = (0..<rows).map { exp(-s.step * Double($0)) + s.jump }
    func spread(_ from: [Double]) -> [Double] {
        var to = [Double](repeating: 0, count: rows), total = 0.0
        for r in first..<last {
            for q in first..<last { to[r] += from[q] * kernel[abs(r - q)] }
            total += to[r]
        }
        return to.map { $0 / total }
    }
    func product(_ column: Int, _ message: [Double]) -> [Double] {
        (0..<rows).map { message[$0] * local[column * rows + $0] }
    }
    let flat = [Double](repeating: 1, count: rows)
    var forward = [flat], backward = flat
    for c in 1..<max(2, columns) where c < columns { forward.append(spread(product(c - 1, forward[c - 1]))) }

    var line = [Double](repeating: .nan, count: columns), blocked = [Bool](repeating: false, count: columns)
    for c in stride(from: columns - 1, through: 0, by: -1) {
        let belief = zip(product(c, forward[c]), backward).map(*)
        let total = belief.reduce(0, +)
        var share = 0.0, at = first
        for r in first..<last {
            let near = belief[max(first, r - s.tolerance)...min(last - 1, r + s.tolerance)].reduce(0, +)
            if near > share { share = near; at = r }
        }
        blocked[c] = scores[c * rows + at].isNaN
        if share >= s.sure * total && !blocked[c] {
            let near = max(first, at - s.tolerance)...min(last - 1, at + s.tolerance)
            line[c] = near.reduce(0.0) { $0 + Double($1) * belief[$1] } / share
        }
        backward = spread(product(c, backward))
    }

    // Behind a person: a straight line between the two sides, only when they agree.
    var c = 0
    while c < columns {
        guard blocked[c] else { c += 1; continue }
        var end = c
        while end < columns && blocked[end] { end += 1 }
        let left = (max(0, c - 4)..<c).last { !line[$0].isNaN }, right = (end..<min(columns, end + 4)).first { !line[$0].isNaN }
        if let left, let right, abs(line[left] - line[right]) <= s.gapRise * Double(rows) {
            for k in (left + 1)..<right {
                line[k] = line[left] + (line[right] - line[left]) * Double(k - left) / Double(right - left)
            }
        }
        c = end
    }
    dropFarPieces(&line, step: s.breakStep * Double(rows))
    return (0..<width).map { x in
        let row = line[min(columns - 1, Int(Double(x) / grid.cell))]
        return row * grid.cell
    }
}

/// Keeps the longest continuous piece and its neighbours; drops pieces that start far above or below
/// the last kept one, such as a path or a shoreline picked up where a tree hides the real edge.
private func dropFarPieces(_ line: inout [Double], step: Double) {
    var pieces: [[Int]] = []
    for c in line.indices where !line[c].isNaN {
        if let last = pieces.last?.last, abs(line[last] - line[c]) <= step { pieces[pieces.count - 1].append(c) } else { pieces.append([c]) }
    }
    guard let main = pieces.indices.max(by: { pieces[$0].count < pieces[$1].count }) else { return }
    var edge = line[pieces[main].last!]
    for piece in pieces[(main + 1)...] {
        if abs(line[piece[0]] - edge) <= step { edge = line[piece.last!] } else { piece.forEach { line[$0] = .nan } }
    }
    edge = line[pieces[main][0]]
    for piece in pieces[..<main].reversed() {
        if abs(line[piece.last!] - edge) <= step { edge = line[piece[0]] } else { piece.forEach { line[$0] = .nan } }
    }
}

/// Learned offline from labelled golf photos (softmax over the rows of each column).
let groundNet = GroundNet(weights: [
    -6, -6.42, 2.03, 1.19, 0.383, -0.142,
    2.33, 9.85, -5.15, -1.22, -0.0729, 0.921,
    -3.13, -3.14, 2.26, 0.742, 0.0436, -0.837,
    -2.32, 1.96, -3.84, -1.09, -0.572, 0.523,
    -0.296, -6.2, 1.93, 0.319, -0.00633, 0.658,
    1.63, -2.21, -2.48, -0.375, 0.00253, -0.111,
    8.07, 25.3, 1.58, 1.85, 0.0974, 0.504,
    3.45, 1.4, -4.87, -3.33, -2.93, 4.98,
    2.49, 1.25, 0.51, 4.91, 1.77,
])
