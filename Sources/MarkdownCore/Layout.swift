import Foundation

/// Page-relative coordinates, bottom-left origin, for both PDFKit and Vision.
struct Fragment {
    var text: String
    var box: CGRect
    var table = false
    var ruledLabel = false
    var checkFigure = false
    var middle: CGPoint { CGPoint(x: box.midX, y: box.midY) }
}

enum Layout {
    typealias Row = [Fragment]

    static func markdown(_ fragments: [Fragment]) throws -> String {
        guard fragments.count <= 20_000 else { throw Limits.tooLarge }
        let sorted = fragments.filter { !$0.text.isEmpty }.sorted { $0.box.maxY > $1.box.maxY }
        // A rotated marginal label is still content. Reading it in the
        // middle of a sentence breaks both the paragraph and column order.
        var margin: [Fragment] = []
        var rows: [Row] = []
        for fragment in sorted {
            let frame = fragment.box
            if !fragment.table, frame.height > 0.12, frame.height > 3 * frame.width,
               frame.maxX < 0.1 || frame.minX > 0.9 {
                margin.append(fragment)
                continue
            }
            if let last = rows.last?.first, !last.table, !fragment.table,
               abs(fragment.box.maxY - last.box.maxY) < 0.55 * min(last.box.height, fragment.box.height) {
                rows[rows.count - 1].append(fragment)
            } else {
                rows.append([fragment])
            }
        }
        for i in rows.indices {
            rows[i].sort { $0.box.minX < $1.box.minX }
            splitLeader(in: &rows[i])
        }
        rows = readingOrder(rows)
        let heights = sorted.filter { !$0.table }.map(\.box.height).sorted()
        let normal = heights.isEmpty ? 0 : heights[heights.count / 2]
        var vocabulary: Set<String>?
        var blocks = Blocks()
        var i = 0
        while i < rows.count {
            try Task.checkCancellation()
            let row = rows[i]
            if let end = tableEnd(rows, at: i) {
                var matrix = rows[i..<end].map { cells in
                    var fields = cells.map { numericSign($0.text) }
                    fields[0] = labelWithoutLeaders(fields[0]) ?? fields[0]
                    return fields
                }
                if row.contains(where: isNumber) {
                    // A headerless grid still needs a Markdown header. Never
                    // promote the first observation into a column label.
                    matrix.insert(Array(repeating: "", count: row.count), at: 0)
                }
                if row.count >= 4, row.count.isMultiple(of: 2), !matrix[0][0].isEmpty,
                   matrix[0].prefix(row.count / 2).elementsEqual(matrix[0].suffix(row.count / 2)) {
                    let mid = row.count / 2
                    try blocks.add(Markdown.table(matrix.map { Array($0.prefix(mid)) }))
                    try blocks.add(Markdown.table(matrix.map { Array($0.suffix(mid)) }))
                } else {
                    try blocks.add(Markdown.table(matrix))
                }
                i = end
            } else {
                let first = row[0]
                var text = row.map(\.text).joined(separator: " ")
                if row.count == 1, !first.table, text.count < 110, heights.count >= 4,
                   normal > 0, first.box.height >= 1.35 * normal, first.box.height < 3.5 * normal, !text.contains("\n"),
                   !text.hasSuffix("."), !text.hasPrefix("#") {
                    text = (first.box.height >= 1.75 * normal ? "# " : "## ") + text
                } else if row.count == 1 {
                    while i + 1 < rows.count, rows[i + 1].count == 1,
                          wraps(rows[i][0], into: rows[i + 1][0]) {
                        i += 1
                        let next = rows[i][0].text
                        if text.last == "\u{00ad}" {
                            text.removeLast()
                        } else if text.last == "-" {
                            if vocabulary == nil { vocabulary = pageWords(sorted) }
                            let left = String(text.dropLast().reversed().prefix(while: \.isLetter).reversed())
                            let right = String(next.prefix(while: \.isLetter))
                            if !left.isEmpty, !right.isEmpty,
                               vocabulary?.contains((left + right).lowercased()) == true,
                               vocabulary?.contains((left + "-" + right).lowercased()) == false {
                                text.removeLast()
                            }
                        } else {
                            text.append(" ")
                        }
                        text += next
                    }
                }
                try blocks.add(text)
                i += 1
            }
        }
        for label in margin { try blocks.add(label.text) }
        return blocks.text
    }

    // Dotted leaders in a statistical table can be longer than the row
    // label. Remove only trailing runs. Keep punctuation in the label.
    private static func labelWithoutLeaders(_ label: String) -> String? {
        guard label.hasSuffix(".") else { return nil }
        let run = label.reversed().prefix { $0 == "." || $0.isWhitespace }
        guard run.filter({ $0 == "." }).count >= 5 else { return nil }
        let value = String(label.dropLast(run.count)).trimmed
        return value.isEmpty ? nil : value
    }

    /// PDFKit may include the first value in a statistical label, even
    /// when the dotted leader touches that value. Keep the printed number
    /// intact. A contents page with a single page number isn't a table.
    private static func splitLeader(in row: inout Row) {
        guard row.count >= 4, !row[0].table, row[0].text.contains("."),
              row.dropFirst().lazy.filter(isNumber).prefix(3).count == 3 else { return }
        let text = row[0].text
        guard text.last?.isNumber == true, text.count <= 256 else { return }
        var start = text.endIndex
        while let last = text[..<start].last, last.isNumber || last == "," {
            start = text.index(before: start)
        }
        if text[..<start].last == ".", text[..<start].dropLast().last?.isNumber == true {
            start = text.index(before: start)
            while let last = text[..<start].last, last.isNumber || last == "," {
                start = text.index(before: start)
            }
        }
        if let sign = text[..<start].last, "+-−".contains(sign) { start = text.index(before: start) }
        guard let label = labelWithoutLeaders(String(text[..<start]).trimmed), label.contains(where: \.isLetter) else { return }
        var value = row[0]
        value.text = String(text[start...])
        let width = min(value.box.width / 2, max(row[1].box.width, row[2].box.width))
        value.box.origin.x = value.box.maxX - width
        value.box.size.width = width
        row[0].box.size.width -= width
        row[0].text = label
        row[0].ruledLabel = true
        row.insert(value, at: 1)
    }

    private static func isCompact(_ cell: Fragment) -> Bool {
        cell.text.count <= 60 || (labelWithoutLeaders(cell.text)?.count ?? Int.max) <= 60
    }

    /// Require a rectangular run with consistent column positions.
    /// Section breaks can isolate a single strongly marked numeric record.
    private static func tableEnd(_ rows: [Row], at start: Int) -> Int? {
        let header = rows[start]
        guard (2...40).contains(header.count),
              header.allSatisfy({ !$0.table && isCompact($0) && !$0.text.contains("\n") }),
              header.contains(where: { $0.text.contains(where: \.isLetter) }) else { return nil }
        var end = start + 1
        var numeric = 0
        while end < rows.count {
            let row = rows[end]
            guard row.count == header.count,
                  rows[end - 1][0].box.midY - row[0].box.midY <= max(0.11, 4 * row[0].box.height),
                  zip(row, header).allSatisfy({ item, anchor in
                      isCompact(item) && !item.text.contains("\n") &&
                          (abs(item.box.minX - anchor.box.minX) < 0.035 ||
                           abs(item.box.midX - anchor.box.midX) < 0.032 ||
                           abs(item.box.maxX - anchor.box.maxX) < 0.035)
                  }) else { break }
            if row.contains(where: isNumber) { numeric += 1 }
            if end == start + 2 && numeric == 0 { return nil }
            end += 1
        }
        if end - start < 3 {
            guard rows[start..<end].allSatisfy({
                let numeric = $0.dropFirst().filter(isNumber).count
                return ($0[0].ruledLabel || labelWithoutLeaders($0[0].text) != nil) && numeric >= 3
            }) else { return nil }
        }
        guard numeric * 2 >= end - start - 1 else { return nil }
        return end
    }

    private static func isNumber(_ cell: Fragment) -> Bool {
        cell.text.count < 24 && cell.text.contains(where: \.isNumber) && !cell.text.contains(where: \.isLetter)
    }

    // Keep headings and full-width figures as boundaries. Within each
    // section, require substantial prose on both sides of a real gutter.
    private static func readingOrder(_ rows: [Row]) -> [Row] {
        var ordered: [Row] = []
        var start = 0
        while start < rows.count {
            var end = start
            var left = 0, right = 0
            var leftEdge: CGFloat = 0, rightEdge: CGFloat = 1
            while end < rows.count, rows[end].count <= 4, rows[end].allSatisfy({
                !$0.table && ($0.box.maxX < 0.515 || $0.box.minX > 0.485)
            }) {
                for item in rows[end] {
                    let prose = item.text.count >= 22 && item.box.width >= 0.18
                    if item.box.midX < 0.5 {
                        if prose { left += 1 }
                        leftEdge = max(leftEdge, item.box.maxX)
                    } else {
                        if prose { right += 1 }
                        rightEdge = min(rightEdge, item.box.minX)
                    }
                }
                end += 1
            }
            if left >= 2 && right >= 2 && rightEdge - leftEdge > 0.005 {
                for side in [true, false] {
                    for row in rows[start..<end] {
                        let portion = row.filter { ($0.box.midX < 0.5) == side }
                        if !portion.isEmpty { ordered.append(portion) }
                    }
                }
            } else {
                ordered += rows[start..<end]
            }
            if end < rows.count { ordered.append(rows[end]) }
            start = end + 1
        }
        return ordered
    }

    private static func wraps(_ a: Fragment, into b: Fragment) -> Bool {
        guard !a.table, !b.table, a.text.count >= 26, a.box.width >= 0.20,
              a.text.contains(where: \.isLetter), !a.text.contains("\n"), !b.text.contains("\n"),
              let initial = b.text.first, !"#•–·*-".contains(initial) else { return false }
        let height = a.box.height
        let advance = a.box.midY - b.box.midY
        let indent = a.box.minX - b.box.minX
        let continues = abs(indent) <= 0.009 || (initial.isLowercase && indent > 0 && indent <= 0.03)
        return continues && abs(height - b.box.height) <= 0.2 * height
            && advance >= 0.8 * height && advance <= 1.55 * height
    }

    // A printed hyphen can belong to the word. Remove it only when the
    // page itself gives an unambiguous spelling of the complete word.
    private static func pageWords(_ fragments: [Fragment]) -> Set<String> {
        var words = Set<String>()
        for line in fragments where !line.table {
            for word in line.text.split(whereSeparator: { !$0.isLetter && $0 != "-" }) {
                words.insert(word.lowercased())
            }
        }
        return words
    }

    static func numericSign(_ value: String) -> String {
        let text = value.trimmed
        guard let sign = text.first, "+-−".contains(sign) else { return text }
        let number = String(text.dropFirst()).trimmed
        guard number.first?.isNumber == true,
              number.allSatisfy({ $0.isNumber || ",.%".contains($0) }) else { return text }
        return (sign == "−" ? "-" : String(sign)) + number
    }
}
