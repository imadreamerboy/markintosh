import Foundation

/// A tilted grid may be returned with two labels in one cell and a blank
/// in the next. Use physical baselines only if the whole grid agrees.
enum TableGeometry {
    /// Vision can stack a heading and the first amount in a single cell.
    /// A geometric split is safe only when each printed line lands in the
    /// same column, within the original row and adjoining empty cells.
    static func preservesCells(_ matrix: [[String]], in proposal: [[String]]) -> Bool {
        guard let width = matrix.first?.count, width > 0, proposal.count == matrix.count,
              matrix.allSatisfy({ $0.count == width }), proposal.allSatisfy({ $0.count == width })
        else { return false }
        for column in 0..<width {
            var claimed = Set<Int>()
            for row in matrix.indices where !matrix[row][column].isEmpty {
                let parts = matrix[row][column].split(whereSeparator: \.isNewline).map { String($0).trimmed }
                if parts.count == 1 {
                    guard parts[0] == proposal[row][column] else { return false }
                    continue
                }
                guard (2...16).contains(parts.count),
                      let offset = parts.firstIndex(of: proposal[row][column]) else { return false }
                let start = row - offset
                guard start >= 0, start + parts.count <= proposal.count else { return false }
                for (i, part) in parts.enumerated() {
                    let target = start + i
                    guard target == row || matrix[target][column].isEmpty,
                          claimed.insert(target).inserted, proposal[target][column] == part else { return false }
                }
            }
        }
        return true
    }

    /// Accept new observations only in previously empty positions. Even a
    /// complete second grid cannot move, change or remove an existing cell.
    static func fillingBlanks(_ matrix: [[String]], lines: [Fragment], additional: [Fragment]) -> [[String]] {
        let new = additional.filter { value in
            value.text.count <= 16 && !value.text.contains(where: \.isWhitespace) &&
            value.text.contains(where: { $0.isLetter || $0.isNumber }) &&
            !lines.contains { known in
                abs(known.middle.y - value.middle.y) < 0.65 * max(known.box.height, value.box.height)
                && (known.box.minX - 0.007...known.box.maxX + 0.007).contains(value.middle.x)
            }
        }
        guard !new.isEmpty, let proposal = aligned(lines + new), proposal.count == matrix.count,
              zip(matrix, proposal).allSatisfy({ original, proposed in
                  original.count == proposed.count && zip(original, proposed).allSatisfy { $0.isEmpty || $0 == $1 }
              }) else { return matrix }
        return proposal
    }

    /// Two aligned columns of sentences can look like a table to Vision.
    /// Require actual line wraps and several sentence endings on both sides.
    /// Read each column top to bottom without changing any words.
    static func columnsOfProse(_ rows: [[String]]) -> String? {
        guard rows.count >= 6, rows.allSatisfy({ $0.count == 2 }) else { return nil }
        var paragraphs: [String] = []
        for column in 0..<2 {
            let lines = rows.map { $0[column].singleLine }
            guard lines.allSatisfy({ $0.count >= 6 && $0.contains(where: \.isLetter) }),
                  lines.filter({ $0.split(separator: " ").count >= 4 }).count * 2 >= lines.count else { return nil }
            var wraps = 0, endings = 0
            var paragraph = ""
            for value in lines {
                if !paragraph.isEmpty, value.first?.isLowercase == true, paragraph.last != "." {
                    if !paragraph.hasSuffix("-") { paragraph.append(" ") }
                    wraps += 1
                } else if !paragraph.isEmpty {
                    paragraphs.append(paragraph)
                    paragraph = ""
                }
                paragraph += value
                if let last = value.last, ".!?".contains(last) {
                    paragraphs.append(paragraph)
                    paragraph = ""
                    endings += 1
                }
            }
            if !paragraph.isEmpty { paragraphs.append(paragraph) }
            guard wraps >= 3, endings >= 2 else { return nil }
        }
        return paragraphs.joined(separator: "\n\n")
    }

    static func aligned(_ lines: [Fragment]) -> [[String]]? {
        guard (8...2400).contains(lines.count) else { return nil }
        let heights = lines.map(\.box.height).sorted()
        let height = heights[heights.count / 2]
        guard height > 0, heights.last! < 2.2 * height else { return nil }
        var columns: [[Fragment]] = []
        for line in lines.sorted(by: { $0.box.minX < $1.box.minX }) {
            if let anchor = columns.last?.first, line.box.minX - anchor.box.minX < 0.045 {
                columns[columns.count - 1].append(line)
            } else {
                columns.append([line])
            }
        }
        guard (2...20).contains(columns.count), columns.allSatisfy({ $0.count >= 2 }) else { return nil }
        let heads = columns.compactMap { $0.max { $0.box.midY < $1.box.midY } }
        let first = heads[0].middle
        let last = heads[heads.count - 1].middle
        guard last.x - first.x > 0.15,
              heads.allSatisfy({ $0.text.contains(where: \.isLetter) }) else { return nil }
        let slope = (last.y - first.y) / (last.x - first.x)
        guard abs(slope) < 0.085 else { return nil }

        var cells: [(y: CGFloat, column: Int, text: String)] = []
        for (index, column) in columns.enumerated() {
            for line in column {
                cells.append((line.box.midY - slope * line.box.midX, index, line.text))
            }
        }
        cells.sort { $0.y > $1.y }
        var result: [[String]] = []
        var top = CGFloat.infinity
        for cell in cells {
            if top - cell.y > height * 0.62 {
                guard top - cell.y >= height * 0.9 else { return nil }
                result.append(Array(repeating: "", count: columns.count))
                top = cell.y
            }
            guard result[result.count - 1][cell.column].isEmpty else { return nil }
            result[result.count - 1][cell.column] = Layout.numericSign(cell.text)
        }
        guard result.count >= 3,
              (result[0].allSatisfy({ !$0.isEmpty }) ||
               (result.count >= 8 && result[0].filter(\.isEmpty).count == 1 && !result[0][0].isEmpty)),
              result.allSatisfy({ $0.filter { !$0.isEmpty }.count >= 2 }),
              result.count * columns.count * 2 <= lines.count * 3 else { return nil }
        return result
    }
}
