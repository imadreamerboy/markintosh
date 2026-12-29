import Foundation

enum OfficeText {
    private typealias Links = [String: Parts.Relationship]

    static func word(_ parts: Parts) throws -> String {
        let file = "word/document.xml"
        let document = try parts.xml(file)
        guard let body = document.child("body") else { throw ConversionError("The Word document has no body.") }
        let links = try parts.links(for: file)
        let numbered = try orderedLists(parts)
        var output = Blocks()
        var inList = false
        var markerWidths = [Int](repeating: 2, count: 9)
        for item in body.elements {
            try Task.checkCancellation()
            switch item.tag {
            case "p":
                let style = item.child("pPr")?.child("pStyle")?.attr("val")?.lowercased() ?? ""
                var text = inline(item, links: links).trimmed
                guard !text.isEmpty else { continue }
                if style == "title" { text = "# " + text }
                if style.hasPrefix("heading"), let digit = style.last?.wholeNumberValue {
                    text = String(repeating: "#", count: min(6, max(1, digit))) + " " + text
                }
                let list = item.child("pPr")?.child("numPr")
                let isList = list != nil || style.hasPrefix("listbullet") || style.hasPrefix("listnumber")
                if isList {
                    if !inList { markerWidths = [Int](repeating: 2, count: 9) }
                    let level = min(8, max(0, Int(list?.child("ilvl")?.attr("val") ?? "") ?? 0))
                    let key = list?.child("numId")?.attr("val") ?? ""
                    let ordered = numbered[key]?[level] ?? style.hasPrefix("listnumber")
                    let marker = ordered ? "1. " : "- "
                    markerWidths[level] = marker.count
                    text = String(repeating: " ", count: markerWidths.prefix(level).reduce(0, +)) + marker + text
                }
                try output.add(text, separator: inList && isList ? "\n" : "\n\n")
                inList = isList
            case "tbl":
                try output.add(table(item, links: links))
                inList = false
            case "sectPr": break
            default:
                for paragraph in item.descendants("p") { try output.add(inline(paragraph, links: links).trimmed) }
            }
        }
        if !body.descendants("drawing").isEmpty {
            parts.note("Embedded pictures are not transcribed.")
        }
        return output.text
    }

    private static func orderedLists(_ parts: Parts) throws -> [String: [Int: Bool]] {
        guard parts.contains("word/numbering.xml") else { return [:] }
        let root = try parts.xml("word/numbering.xml")
        var formats: [String: [Int: Bool]] = [:], ids: [String: [Int: Bool]] = [:]
        for item in root.children("abstractNum") {
            guard let key = item.attr("abstractNumId") else { continue }
            for level in item.children("lvl") {
                guard let depth = Int(level.attr("ilvl") ?? "0"), (0...8).contains(depth),
                      let marker = level.child("numFmt")?.attr("val") else { continue }
                formats[key, default: [:]][depth] = marker != "bullet" && marker != "none"
            }
        }
        for item in root.children("num") {
            if let key = item.attr("numId"), let format = item.child("abstractNumId")?.attr("val") {
                ids[key] = formats[format]
            }
        }
        return ids
    }

    private static func inline(_ node: XMLElement, links: Links) -> String {
        switch node.tag {
        case "t": return Markdown.literal(node.value)
        case "tab": return "\t"
        case "br", "cr": return "\n"
        case "del", "delText", "instrText", "pPr", "rPr", "drawing": return ""
        default: break
        }
        var text = node.elements.map { inline($0, links: links) }.joined()
        if node.tag == "r", let properties = node.child("rPr"), !text.trimmed.isEmpty {
            let leading = String(text.prefix(while: \.isWhitespace))
            let trailing = String(text.reversed().prefix(while: \.isWhitespace).reversed())
            text = text.trimmed
            for (tag, mark) in [("b", "**"), ("i", "*"), ("strike", "~~")] {
                if let flag = properties.child(tag), !["0", "false", "off"].contains(flag.attr("val") ?? "1") {
                    text = mark + text + mark
                }
            }
            text = leading + text + trailing
            if let id = properties.child("hlinkClick")?.relationshipID {
                text = Markdown.link(text, links[id]?.target)
            }
        }
        if node.tag == "hyperlink", let id = node.relationshipID { return Markdown.link(text, links[id]?.target) }
        return text
    }

    private static func table(_ table: XMLElement, links: Links, slide: Bool = false) throws -> String {
        var rows: [[String]] = []
        let source = table.children("tr")
        for row in source {
            try Task.checkCancellation()
            let start = slide ? nil : row.child("trPr")?.child("gridBefore")?.attr("val")
            guard let offset = Int(start ?? "0"), (0...512).contains(offset) else { throw Limits.tooLarge }
            try Markdown.checkTable(columns: offset, rows: source.count)
            var fields = Array(repeating: "", count: offset)
            var covered = 0
            for cell in row.children("tc") {
                // DrawingML includes a physical cell for each covered
                // position. Word omits horizontally covered cells.
                let horizontal = slide && ["1", "true"].contains(cell.attr("hMerge") ?? "")
                let vertical = slide && ["1", "true"].contains(cell.attr("vMerge") ?? "")
                if horizontal && covered > 0 { covered -= 1; continue }
                let attribute = slide ? cell.attr("gridSpan") : cell.child("tcPr")?.child("gridSpan")?.attr("val")
                let span = Int(attribute ?? "1") ?? 1
                guard (1...512).contains(span), fields.count <= 512 - span else { throw Limits.tooLarge }
                try Markdown.checkTable(columns: fields.count + span, rows: source.count)
                let paragraphs = slide ? cell.child("txBody")?.children("p") ?? [] : cell.descendants("p")
                let content = paragraphs.map { inline($0, links: links) }.joined(separator: "\n")
                fields.append(horizontal || vertical ? "" : content)
                fields.append(contentsOf: repeatElement("", count: span - 1))
                covered = span - 1
            }
            rows.append(fields)
        }
        return try Markdown.table(rows)
    }

    static func slides(_ parts: Parts) throws -> String {
        let file = "ppt/presentation.xml"
        let presentation = try parts.xml(file)
        let links = try parts.links(for: file)
        var output = Blocks()
        for (index, item) in (presentation.child("sldIdLst")?.children("sldId") ?? []).enumerated() {
            try Task.checkCancellation()
            guard let id = item.relationshipID, let link = links[id], !link.external else {
                throw ConversionError("Couldn’t locate slide \(index + 1).")
            }
            let slide = try parts.xml(link.target)
            let refs = try parts.links(for: link.target)
            var title = ""
            var body = Blocks()
            func visit(_ shape: XMLElement) throws {
                switch shape.tag {
                case "sp":
                    let kind = shape.descendants("ph").first?.attr("type")
                    let paragraphs = shape.child("txBody")?.children("p") ?? []
                    let values = paragraphs.map { inline($0, links: refs).trimmed }.filter { !$0.isEmpty }
                    if ["title", "ctrTitle"].contains(kind), title.isEmpty {
                        title = values.joined(separator: " ")
                    } else {
                        try body.add(values.map { values.count > 1 ? "- " + $0 : $0 }.joined(separator: "\n"))
                    }
                case "graphicFrame":
                    for grid in shape.descendants("tbl") { try body.add(table(grid, links: refs, slide: true)) }
                    if !shape.descendants("chart").isEmpty { parts.note("Chart data is omitted.") }
                case "grpSp", "spTree": for child in shape.elements { try visit(child) }
                case "pic": parts.note("Embedded pictures are not transcribed.")
                default: break
                }
            }
            if let shapes = slide.child("cSld")?.child("spTree") { try visit(shapes) }
            try output.add("## " + (title.isEmpty ? "Slide \(index + 1)" : title))
            try output.add(body.text)
            if let notes = refs.values.first(where: { $0.type.hasSuffix("/notesSlide") && !$0.external }) {
                let notesPage = try parts.xml(notes.target)
                for shape in notesPage.descendants("sp") where shape.descendants("ph").first?.attr("type") == "body" {
                    let text = shape.descendants("p").map { inline($0, links: [:]) }.joined(separator: "\n").trimmed
                    if !text.isEmpty { try output.add("### Notes\n\n" + text) }
                }
            }
        }
        return output.text
    }
}
