import Foundation
import Testing
@testable import Markintosh

@Test func pageEditsUseUTF16AndDoNotEatPageBreaks() throws {
    var map = PageMap([NSRange(location: 0, length: 3), NSRange(location: 5, length: 4)])
    var text = "A🌊\n\nText"
    let first = map.replacement(for: 0, with: "Café 👋")
    let edit = try #require(first)
    text = (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
    #expect(text == "Café 👋\n\nText")
    #expect((text as NSString).substring(with: map.spans[1]) == "Text")
    let last = map.replacement(for: 1, with: "Last")
    let next = try #require(last)
    #expect((text as NSString).replacingCharacters(in: next.range, with: next.text) == "Café 👋\n\nLast")
    let spanning = map.record(NSRange(location: 4, length: 7), delta: -7)
    let inside = map.record(NSRange(location: 0, length: 0), delta: 4)
    #expect(!spanning && inside)
    #expect(map.spans[1].location == "1234Café 👋\n\n".utf16.count)
}

@Test func consecutiveBlankPagesCanBeFilledInAnyOrder() throws {
    for order in [[0, 1, 3, 5], [1, 5, 3, 0], [3, 5, 0, 1]] {
        var map = PageMap([(0, 0), (0, 0), (0, 1), (1, 0), (3, 1), (4, 0)].map { NSRange(location: $0.0, length: $0.1) })
        var text = "C\n\nE"
        let content = ["A", "B", "C", "D", "E", "F"]
        for page in order {
            let change = map.replacement(for: page, with: content[page])
            let edit = try #require(change)
            text = (text as NSString).replacingCharacters(in: edit.range, with: edit.text)
            for i in map.spans.indices where map.spans[i].length > 0 {
                #expect((text as NSString).substring(with: map.spans[i]) == content[i])
            }
        }
        #expect(text == content.joined(separator: "\n\n"))
    }
}

@Test func previewHasInertLinksAndKeepsBlankTableCells() async throws {
    let source = """
    # Heading
    Read the [note](https://example.com) ![label](https://example.com/a.png)

    | Site | Empty | Change |
    |---|---|---|
    | Crest | | −8% |
    """
    let rendered = try await RenderedMarkdown.parse(source)
    #expect(rendered.blocks.count == 3)
    if case .heading(let level, let title) = rendered.blocks.first {
        #expect(level == 1 && String(title.characters) == "Heading")
    } else { Issue.record("Missing heading") }
    if case .paragraph(let value, _, _, _) = rendered.blocks.dropFirst().first {
        #expect(String(value.characters) == "Read the note label")
        for run in value.runs {
            #expect(run.link == nil && run.imageURL == nil)
        }
    } else { Issue.record("Missing paragraph") }
    if case .table(let rows, let header) = rendered.blocks.last {
        #expect(header)
        #expect(rows.count == 2 && rows[1].map { String($0.characters) } == ["Crest", "", "−8%"])
    } else { Issue.record("Missing table") }
}

@Test func aLongPreviewUsesTheCurrentEditedPageInUTF16() {
    let start = String(repeating: "🌊", count: RenderedMarkdown.byteLimit / 4)
    let text = start + "\n\nLast"
    let map = PageMap([NSRange(location: 0, length: start.utf16.count),
                       NSRange(location: start.utf16.count + 2, length: 4)])
    var item = QueueItem(input: .file(URL(fileURLWithPath: "/Long.pdf")))
    item.text = text
    item.pageMap = map
    item.page = 1
    #expect(item.previewPage == "Last")
    #expect(item.text.utf8.count > RenderedMarkdown.byteLimit)
    item.pageMap = nil
    #expect(item.previewPage == nil)
}
