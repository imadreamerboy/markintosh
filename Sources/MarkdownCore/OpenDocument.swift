import Foundation

enum OpenDocument {
    static func read(_ parts: Parts) throws -> String {
        let root = try parts.xml("content.xml")
        guard let content = root.child("body")?.elements.first else {
            throw ConversionError("The OpenDocument file has no body.")
        }
        var result = Blocks()
        var spaceBudget = Limits.output
        func visit(_ node: XMLElement, level: Int = 0) throws {
            try Task.checkCancellation()
            switch node.tag {
            case "p":
                let prefix = level > 0 ? String(repeating: "  ", count: level - 1) + "- " : ""
                try result.add(prefix + inline(node, spaces: &spaceBudget).trimmed, separator: level > 0 ? "\n" : "\n\n")
            case "h":
                let depth = max(1, min(6, Int(node.attr("outline-level") ?? "") ?? 1))
                try result.add(String(repeating: "#", count: depth) + " " + inline(node, spaces: &spaceBudget).trimmed)
            case "table":
                let table = try grid(node, spreadsheet: content.tag == "spreadsheet", spaces: &spaceBudget)
                if !table.isEmpty, content.tag == "spreadsheet", let title = node.attr("name") {
                    try result.add("## " + Markdown.literal(title))
                }
                try result.add(table)
            case "image": parts.note("Embedded pictures are not transcribed.")
            case "tracked-changes", "annotation", "forms", "scripts": break
            default:
                if node.tag == "page", let title = node.attr("name") { try result.add("## " + Markdown.literal(title)) }
                for child in node.elements { try visit(child, level: node.tag == "list" ? level + 1 : level) }
            }
        }
        try visit(content)
        return result.text
    }

    private static func inline(_ node: XMLElement, spaces: inout Int, literal: Bool = false) throws -> String {
        switch node.tag {
        case "annotation", "tracked-changes", "forms", "scripts": return ""
        default: break
        }
        if node.tag == "s" {
            guard let count = Int(node.attr("c") ?? "1"), count > 0, count <= spaces else { throw Limits.tooLarge }
            spaces -= count
            return String(repeating: " ", count: count)
        }
        if node.tag == "tab" { return "\t" }
        if node.tag == "line-break" { return "\n" }
        let text = try (node.children ?? []).map { child in
            if let element = child as? XMLElement { return try inline(element, spaces: &spaces, literal: literal) }
            let value = child.kind == .text ? child.stringValue ?? "" : ""
            return literal ? value : Markdown.literal(value)
        }.joined()
        return node.tag == "a" && !literal ? Markdown.link(text, node.attr("href")) : text
    }

    private static func grid(_ node: XMLElement, spreadsheet: Bool, spaces: inout Int) throws -> String {
        var rows: [[String]] = []
        var bytes = 0, width = 0, pending = 0
        for line in node.descendants("table-row") {
            try Task.checkCancellation()
            var fields: [String] = []
            var gaps = 0
            for cell in line.elements where ["table-cell", "covered-table-cell"].contains(cell.tag) {
                let repeated = Int(cell.attr("number-columns-repeated") ?? "1") ?? 1
                guard repeated > 0 else { throw Limits.tooLarge }
                let text = try cell.children("p").map { try inline($0, spaces: &spaces, literal: spreadsheet) }.joined(separator: "\n")
                let value: String
                if !text.isEmpty {
                    value = text
                } else {
                    let type = cell.attr("value-type") ?? ""
                    let key = ["boolean", "date", "time", "string"].contains(type) ? type + "-value" : "value"
                    let stored = cell.attr(key) ?? ""
                    value = spreadsheet ? stored : Markdown.literal(stored)
                }
                if value.isEmpty {
                    // A producer can pad the sheet all the way to its last column.
                    gaps = min(gaps + min(513, repeated), 513)
                    continue
                }
                guard repeated <= 512, fields.count + gaps + repeated <= 512 else { throw Limits.tooLarge }
                fields.append(contentsOf: repeatElement("", count: gaps))
                fields.append(contentsOf: repeatElement(value, count: repeated))
                gaps = 0
            }
            guard let repeated = Int(line.attr("number-rows-repeated") ?? "1"), repeated > 0 else {
                throw Limits.tooLarge
            }
            if fields.isEmpty {
                // Empty padding at the bottom of a sheet may span a million
                // rows. Materialise a gap only between two populated rows.
                if !rows.isEmpty { pending = min(250_001, pending + min(repeated, 250_001)) }
                continue
            }
            guard (1...100_000).contains(repeated) else { throw Limits.tooLarge }
            width = max(width, fields.count)
            guard rows.count + pending + repeated <= 250_000 / width else { throw Limits.tooLarge }
            bytes += fields.reduce(0) { $0 + $1.utf8.count } * repeated
            guard bytes <= Limits.output else { throw Limits.tooLarge }
            rows.append(contentsOf: repeatElement([], count: pending))
            pending = 0
            rows.append(contentsOf: repeatElement(fields, count: repeated))
        }
        return try Markdown.table(rows, literal: spreadsheet)
    }
}
