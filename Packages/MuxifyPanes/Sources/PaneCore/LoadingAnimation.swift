import Foundation

/// Pick once for the Window. Each Pane uses the time since loading began.
public enum LoadingAnimation: CaseIterable, Sendable {
    case typed, light, settling
    public static let columns = 34, rows = 13

    public static let firstPassMilliseconds = 400

    /// Finish the first stroke one 50 ms frame before the cover can leave. Later loops keep their usual speed.
    public func presentationFrame(at time: Duration, columns: Int, rows: Int) -> String {
        let compact = columns < Self.columns || rows < Self.rows
        let end: Int
        switch self {
        case .typed: end = compact ? 1500 : 2000
        case .light: end = compact ? 1430 : 2300
        case .settling: end = 1700
        }
        let ms = Self.milliseconds(time)
        let stroke = Self.firstPassMilliseconds - 50
        let position = ms < stroke ? ms * end / stroke : end + max(0, ms - Self.firstPassMilliseconds)
        let time = Duration.milliseconds(position)
        let picture = frame(at: time, columns: columns, rows: rows)
        guard self == .typed, !picture.isEmpty else { return picture }
        // Keep the entire shape visible even when the cursor has only drawn the first cell.
        if compact {
            let width = min(columns, Self.message.count + 1)
            return picture.padding(toLength: width, withPad: "░", startingAt: 0)
        }
        var grid = Array(picture)
        for cell in Self.cells where grid[cell.offset] == " " { grid[cell.offset] = "░" }
        return String(grid)
    }

    public static func pick(using random: inout some RandomNumberGenerator) -> Self {
        allCases.randomElement(using: &random)!
    }

    public func frame(at time: Duration, columns: Int, rows: Int) -> String {
        guard columns > 0, rows > 0 else { return "" }
        let ms = Self.milliseconds(time)
        guard columns >= Self.columns, rows >= Self.rows else { return line(at: ms, width: columns) }

        let written = ms % 3200 * Self.cells.count / 1900
        let light = Double(ms % 2400) / 2400 * Double(Self.columns + 26) - 13
        var grid = Self.blank
        for (index, cell) in Self.cells.enumerated() {
            let value: Character
            switch self {
            case .typed:
                if index > written { continue }
                value = index == written ? "█" : cell.ink
            case .light:
                let distance = abs(Double(cell.column) + Double(cell.row) * 0.7 - 4 - light)
                let extra = distance < 2.5 ? 2 : distance < 5.5 ? 1 : 0
                value = Self.shades[min(4, max(1, cell.shade - 1) + extra)]
            case .settling:
                value = Self.settle(cell.ink, column: cell.column, row: cell.row, at: ms)
            }
            grid[cell.offset] = value
        }
        if self == .typed, written >= Self.cells.count, Self.blinks(ms) { grid[grid.count - 1] = "█" }
        return String(grid)
    }

    public static func still(at time: Duration) -> String {
        still(at: time, columns: columns, rows: rows)
    }

    public static func still(at time: Duration, columns: Int, rows: Int) -> String {
        guard columns > 0, rows > 0 else { return "" }
        let cursor = blinks(milliseconds(time))
        guard columns >= Self.columns, rows >= Self.rows else {
            return message.prefix(columns - 1) + (cursor ? "█" : " ")
        }
        var grid = blank
        for cell in cells { grid[cell.offset] = cell.ink }
        if cursor { grid[grid.count - 1] = "█" }
        return String(grid)
    }

    private static let message = "reading the pane"
    private static let shades = Array(" ░▒▓█")
    private static let noise = Array(#"<>/\|{}[]$#*+=-_:;~01"#)

    private static func milliseconds(_ time: Duration) -> Int {
        let parts = max(time, .zero).components
        guard parts.seconds < Int.max / 1000 else { return Int.max }
        return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
    }

    private static func blinks(_ ms: Int) -> Bool { ms % 800 < 400 }

    private func line(at ms: Int, width: Int) -> String {
        switch self {
        case .typed:
            let text = Self.message.prefix(min(width - 1, ms % 2600 / 90))
            return text + (Self.blinks(ms) ? "█" : " ")
        case .light:
            let light = ms / 110 % 14 - 2
            let band = String((0..<10).map { Self.shades[max(1, 4 - abs($0 - light))] })
            return String((band + " " + Self.message).prefix(width))
        case .settling:
            return String(Self.message.prefix(width).enumerated().map { index, ink in
                if ink == " " || Double(ms % 3000) / 1700 > Self.hash(index, 3) { return ink }
                let sample = Self.hash(index + ms / 70, ms / 70)
                return Self.noise[Int(sample * Double(Self.noise.count))]
            })
        }
    }

    private static func settle(_ ink: Character, column: Int, row: Int, at ms: Int) -> Character {
        let step = ms / 70
        if ink == " " || Double(ms % 3000) / 1700 > hash(column, row) { return ink }
        if hash(column + step, row) >= 0.55 { return " " }
        return noise[Int(hash(row + step, column) * Double(noise.count))]
    }

    private static func hash(_ x: Int, _ y: Int) -> Double {
        let value = sin(Double(x) * 127.1 + Double(y) * 311.7) * 43758.5
        return value - floor(value)
    }

    private struct Cell {
        let column: Int
        let row: Int
        let shade: Int
        var ink: Character { shades[shade] }
        var offset: Int { row * (columns + 1) + column }
    }

    private static let blank = Array(Array(repeating: String(repeating: " ", count: columns), count: rows).joined(separator: "\n"))
    private static let cells: [Cell] = [
        "     ▒                      ▒",
        "    ▒▒▒█                  █▒▒▒",
        "    ▒▒▒▒█                █▒▒▒▒",
        "    ▒▒▒▒███            ███▒▒▒▒",
        "   ▒▒▒▒▒▒███          ███▒▒▒▒▒▒",
        "   ▒▒▒▒▒▒▒████      ████▒▒▒▒▒▒▒",
        "   ▒▒▒▒▒▒░░░░░█    █░░░░░▒▒▒▒▒▒",
        "  ▒▒▒▒▒░░░░░░░░░░░░░░░░░░░░▒▒▒▒▒",
        "  ▒▒▒▒░░░░░░░░      ░░░░░░░░▒▒▒▒",
        " ▒▒▒▒░░░░░              ░░░░░▒▒▒▒",
        " ▒▒░░░░                    ░░░░▒▒",
        " ▒░░                          ░░▒",
        "░                                ░",
    ].enumerated().flatMap { row, line in
        line.enumerated().compactMap { column, ink -> Cell? in
            guard ink != " ", let shade = shades.firstIndex(of: ink) else { return nil }
            return Cell(column: column, row: row, shade: shade)
        }
    }
}
