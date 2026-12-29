import Foundation

enum Spreadsheet {
    static func read(_ parts: Parts) throws -> String {
        let path = "xl/workbook.xml"
        let workbook = try parts.xml(path)
        let links = try parts.links(for: path)
        let strings = parts.contains("xl/sharedStrings.xml")
            ? try parts.xml("xl/sharedStrings.xml").children("si").map(richText) : []
        let dates1904 = ["true", "1"].contains(workbook.child("workbookPr")?.attr("date1904") ?? "")
        let styles = try formats(parts)
        var output = Blocks()
        for sheet in workbook.child("sheets")?.children("sheet") ?? [] {
            guard let id = sheet.relationshipID, let link = links[id], !link.external,
                  let name = sheet.attr("name") else { throw ConversionError("An Excel sheet is missing.") }
            if ["hidden", "veryHidden"].contains(sheet.attr("state") ?? "") {
                parts.note("Hidden sheets are omitted.")
                continue
            }
            guard link.type.hasSuffix("/worksheet") else {
                parts.note("Only worksheets are included.")
                continue
            }
            let data = try parts.xml(link.target)
            var grid: [[String]] = []
            var width = 0, bytes = 0, position = 0, written = 0
            for row in data.child("sheetData")?.children("row") ?? [] {
                try Task.checkCancellation()
                let cells = row.children("c")
                let implied = cells.first?.attr("r").flatMap { Int($0.drop(while: \.isLetter)) }
                let next = Int(row.attr("r") ?? "") ?? implied ?? position + 1
                guard next > position, next <= 1_048_576 else { throw Limits.tooLarge }
                position = next
                var fields: [String] = []
                for item in cells {
                    let col = try item.attr("r").map(column) ?? fields.count
                    guard col >= fields.count, col < 512 else { throw Limits.tooLarge }
                    fields += repeatElement("", count: col - fields.count)
                    let style = Int(item.attr("s") ?? "0") ?? 0
                    let format = styles.indices.contains(style) ? styles[style] : ""
                    let cached = item.child("v")
                    let raw = cached?.value ?? ""
                    let value: String
                    switch item.attr("t") {
                    case "str" where cached != nil:
                        value = raw
                    case _ where raw.isEmpty && item.child("f")?.attr("t") == "shared" && item.child("f")?.value.isEmpty == true:
                        parts.note("Shared formulas with no saved result are left blank.")
                        value = ""
                    case _ where raw.isEmpty && item.child("f") != nil:
                        guard let formula = item.child("f"), !formula.value.isEmpty else {
                            throw ConversionError("A formula has no saved result.")
                        }
                        parts.note("Formulas without saved results are shown as written.")
                        value = "=" + formula.value
                    case "s":
                        guard let i = Int(raw), strings.indices.contains(i) else {
                            throw ConversionError("Couldn’t read a shared value in \(name).")
                        }
                        value = strings[i]
                    case "b":
                        switch raw {
                        case "1", "true": value = "TRUE"
                        case "0", "false": value = "FALSE"
                        default: value = raw
                        }
                    case "inlineStr": value = item.child("is").map(richText) ?? ""
                    case "str", "e", "d": value = raw
                    default: value = formatted(raw, format: format, dates1904: dates1904)
                    }
                    bytes += value.utf8.count
                    guard bytes <= Limits.output else { throw Limits.tooLarge }
                    fields.append(value)
                }
                guard fields.contains(where: { !$0.isEmpty }) else { continue }
                width = max(width, fields.count)
                let gap = written == 0 ? 0 : position - written - 1
                guard grid.count + gap + 1 <= 250_000 / width else { throw Limits.tooLarge }
                grid.append(contentsOf: repeatElement([], count: gap))
                grid.append(fields)
                written = position
            }
            let table = try Markdown.table(grid, literal: true)
            if !table.isEmpty {
                try output.add("## " + Markdown.literal(name.singleLine))
                try output.add(table)
            }
        }
        return output.text
    }

    private static func richText(_ item: XMLElement) -> String {
        item.elements.filter { $0.tag == "r" || $0.tag == "t" }.map(\.value).joined()
    }

    private static func column(_ coordinate: String) throws -> Int {
        var index = 0
        for letter in coordinate.utf8.prefix(while: { (65...90).contains($0) }) {
            index = 26 * index + Int(letter) - 64
            guard index <= 512 else { throw Limits.tooLarge }
        }
        guard index > 0 else { throw ConversionError("Invalid spreadsheet cell reference.") }
        return index - 1
    }

    private static func formats(_ parts: Parts) throws -> [String] {
        guard parts.contains("xl/styles.xml") else { return [] }
        let styles = try parts.xml("xl/styles.xml")
        var values = [1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00", 9: "0%", 10: "0.00%",
                      14: "yyyy-mm-dd", 15: "dd-mmm-yy", 16: "d-mmm", 17: "mmm-yy",
                      18: "h:mm", 19: "h:mm:ss", 20: "h:mm", 21: "h:mm:ss", 22: "yyyy-mm-dd h:mm"]
        for item in styles.child("numFmts")?.children("numFmt") ?? [] {
            if let id = Int(item.attr("numFmtId") ?? ""), let format = item.attr("formatCode"), format.count <= 256 {
                values[id] = format
            }
        }
        return (styles.child("cellXfs")?.children("xf") ?? []).map {
            values[Int($0.attr("numFmtId") ?? "") ?? -1] ?? ""
        }
    }

    /// Semicolons and percent signs inside quoted units are literal.
    private static func sections(_ format: String) -> [(pattern: String, percent: Bool)] {
        var parts: [(pattern: String, percent: Bool)] = [("", false)]
        var quoted = false
        for character in format {
            if character == "\"" { quoted.toggle() }
            if !quoted && character == ";" {
                guard parts.count < 4 else { return [] }
                parts.append(("", false))
                continue
            }
            if !quoted && character == "%" {
                guard !parts[parts.count - 1].percent else { return [] }
                parts[parts.count - 1].percent = true
            }
            parts[parts.count - 1].pattern.append(character)
        }
        return quoted ? [] : parts
    }

    static func formatted(_ raw: String, format: String, dates1904: Bool = false) -> String {
        guard !format.isEmpty, !format.contains("\\"), !format.contains("["),
              let value = Double(raw), value.isFinite else { return raw }
        let parts = sections(format)
        guard !parts.isEmpty else { return raw }
        let section = value == 0 && parts.count > 2 ? 2 : value < 0 && parts.count > 1 ? 1 : 0
        let (pattern, percent) = parts[section]
        let code = pattern.lowercased()
        if !code.contains("\""), code.contains("yy") || code.contains("d-") || code.contains("h:") {
            guard (0..<2_958_465).contains(value) else { return raw }
            let day = Int(value)
            let reference = dates1904 ? 24_107 : (day < 60 ? 25_568 : 25_569)
            let showTime = code.contains("h:")
            let serial = showTime ? value : Double(day)
            let stamp = Date(timeIntervalSince1970: ((serial - Double(reference)) * 86_400).rounded())
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            let showDate = code.contains("d") || code.contains("y")
            let date = !dates1904 && day == 60 ? "'1900-02-29'" : "yyyy-MM-dd"
            formatter.dateFormat = [showDate ? date : nil,
                                    showTime ? (code.contains("ss") ? "HH:mm:ss" : "HH:mm") : nil]
                .compactMap { $0 }.joined(separator: " ")
            return formatter.string(from: stamp)
        }
        guard pattern.contains("0"),
              !code.contains("e+"), !pattern.contains("_"), !pattern.contains("*"),
              !pattern.contains("/"), abs(value) < 1e15 else { return raw }
        let patternText = pattern.replacingOccurrences(of: "\"", with: "")
        guard let start = patternText.firstIndex(where: { "0#".contains($0) }),
              let end = patternText.lastIndex(where: { "0#".contains($0) }) else { return raw }
        let mask = String(patternText[start...end])
        guard mask.allSatisfy({ "0#.,".contains($0) }) else { return raw }
        let pieces = mask.components(separatedBy: ".")
        let decimals = pieces.count == 2 ? pieces[1].count : 0
        guard decimals <= 10, pieces.count <= 2 else { return raw }
        let prefix = String(patternText[..<start]).trimmingCharacters(in: .whitespaces)
        // Only unquoted commas immediately after the final placeholder
        // scale a value. A grouping comma inside the mask stays in place.
        guard let last = pattern.lastIndex(where: { "0#".contains($0) }) else { return raw }
        let scales = pattern[pattern.index(after: last)...].prefix { $0 == "," }.count
        guard scales <= 10 else { return raw }
        let suffix = String(patternText[patternText.index(after: end)...].dropFirst(scales))
        let magnitude = (section == 1 ? abs(value) : value) / pow(1_000.0, Double(scales))
        let number = NumberFormatter()
        number.locale = Locale(identifier: "en_US_POSIX")
        number.numberStyle = .decimal
        number.roundingMode = .halfUp
        number.usesGroupingSeparator = mask.contains(",")
        number.minimumIntegerDigits = min(32, max(1, pieces[0].filter { $0 == "0" }.count))
        number.minimumFractionDigits = pieces.count == 2 ? pieces[1].filter { $0 == "0" }.count : 0
        number.maximumFractionDigits = decimals
        guard let digits = number.string(from: NSNumber(value: percent ? magnitude * 100 : magnitude)) else { return raw }
        if prefix == "+" && magnitude < 0 { return digits + suffix }
        let gap = prefix.isEmpty || !prefix.last!.isLetter ? "" : " "
        return prefix + gap + digits + suffix
    }
}
