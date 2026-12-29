import Foundation
import Testing
@testable import MarkdownCore

@Test func csvPreservesQuotedDataAndSparseColumns() throws {
    let source = "Site,Note,Change\r\n\"Pier, A\",\"Salt|water\nHe said \"\"OK\"\"\",-8%\r\nB,,+3%\r\n"
    let rows = try Delimited.rows(source, separator: ",")
    #expect(rows == [["Site","Note","Change"],["Pier, A","Salt|water\nHe said \"OK\"","-8%"],["B","","+3%"]])
    let output = try Markdown.table(rows)
    #expect(output.contains("Salt\\|water<br>He said \"OK\""))
    #expect(output.contains("-8%") && output.contains("+3%"))
    #expect(throws: ConversionError.self) { try Delimited.rows("a,b\nc,\"unterminated", separator: ",") }
    #expect(throws: ConversionError.self) { try Delimited.rows("a,b\nc,\"oops\"x", separator: ",") }
}

@Test func plainTextKeepsMarkdownWhitespaceAndUnicode() throws {
    let text = "# Köln  \n\n  - Notes → Łódź\n"
    #expect(try TextReader.decode(Data([0xef,0xbb,0xbf]) + Data(text.utf8)) == text)
    #expect(try TextReader.decode(#require(text.data(using: .utf16))) == text)
    #expect(throws: ConversionError.self) { try TextReader.decode(Data([0x41, 0, 0x7f])) }
}

@Test func htmlUsesUnicodeAndOmitsActiveContent() throws {
    let html = """
    <!DOCTYPE html><html><head><script>doNotInclude()</script></head><body>
    <h1>Relevé de côte</h1><p>Für <strong>März</strong> &amp; München.</p>
    <a href="https://example.org/a(b)">Notes</a><a href="javascript:action()">ignore</a>
    <table><tr><th>Change</th></tr><tr><td>-8%</td></tr></table></body></html>
    """
    let markdown = try WebPage.markdown(Data(html.utf8))
    #expect(markdown.contains("# Relevé de côte"))
    #expect(markdown.contains("Für **März** & München."))
    #expect(markdown.contains("[Notes](https://example.org/a%28b%29)"))
    #expect(!markdown.contains("doNotInclude") && !markdown.contains("javascript:"))
    #expect(markdown.contains("-8%"))
}

@Test func xmlHasNoExternalOrCustomEntityExpansion() throws {
    for entity in ["SYSTEM 'file:///does-not-exist'", "'custom text'"] {
        let input = "<!DOCTYPE a [<!ENTITY file \(entity)>]><a>&file;</a>"
        for html in [true, false] {
            do {
                _ = try Markup.parse(Data(input.utf8), html: html)
                Issue.record("Accepted a custom entity in \(html ? "HTML" : "XML")")
            } catch let error as ConversionError {
                #expect(error.message == "This document contains unsupported XML declarations.")
            }
        }
    }
}

@Test func excelMatchesTheDisplayedUnitsAndKeepsIDs() {
    #expect(Spreadsheet.formatted("-0.07000000000000001", format: "+0%;-0%;0%") == "-7%")
    #expect(Spreadsheet.formatted("0.08", format: "+0%;-0%;0%") == "+8%")
    #expect(Spreadsheet.formatted("27", format: "00000") == "00027")
    #expect(Spreadsheet.formatted("3.75", format: "0.00\" m\"") == "3.75 m")
    #expect(Spreadsheet.formatted("2345.6", format: "\"EUR \" #,##0.00") == "EUR 2,345.60")
    #expect(Spreadsheet.formatted("46382", format: "dd mmm yyyy") == "2026-12-26")
    #expect(Spreadsheet.formatted("0", format: "yyyy-mm-dd", dates1904: true) == "1904-01-01")
    #expect(Spreadsheet.formatted("1.234567890123456", format: "General") == "1.234567890123456")
}

@Test func linksNeverLeaveTheContainer() throws {
    #expect(try Parts.resolve("../slides/slide2.xml", from: "ppt/slides/slide1.xml") == "ppt/slides/slide2.xml")
    #expect(try Parts.resolve("section%20A.xhtml", from: "Book/book.opf") == "Book/section A.xhtml")
    for path in ["../../bad", "%2E%2E/../bad", "file:///tmp/x", "https://example.org", "//remote/data", "..\\x"] {
        #expect(throws: ConversionError.self) { try Parts.resolve(path, from: "a/document.xml") }
    }
}

@Test func largeSparseTablesFailBeforeExpansion() throws {
    // The impossible width in row two must never win over the complete
    // table budget, which row one already exceeds.
    let rows = [Array(repeating: "a", count: 500), Array(repeating: "b", count: 513)]
        + Array(repeating: ["x"], count: 499)
    do {
        _ = try Markdown.table(rows)
        Issue.record("A 500 by 501 grid exceeds the table limit")
    } catch let problem as ConversionError {
        #expect(problem.message.contains("250,000 cells"))
    }
}

@Test func htmlKeepsLiteralSyntaxAndWordBoundaries() throws {
    let source = """
    <html><body><p><span>First </span><span>word</span><em> and </em><b>last</b>.</p>
    <p>&lt;em&gt;plain&lt;/em&gt; &amp; &lt;img src=x&gt;.</p>
    <p><img alt="&lt;arrows&gt;"> <a href="https://example.org/">link</a></p>
    </body></html>
    """
    let text = try WebPage.markdown(Data(source.utf8))
    #expect(text.contains("First word *and* **last**."))
    #expect(!text.contains("<img") && !text.contains("<em>") && !text.contains("<arrows>"))
    #expect(text.contains("[link](https://example.org/)"))
}

@Test func excelChoosesTheCorrectSectionAndKeepsQuotedUnitsLiteral() {
    #expect(Spreadsheet.formatted("0", format: "+0%;-0%;0%") == "0%")
    #expect(Spreadsheet.formatted("-0.07", format: "0%;(0%);0%") == "(7%)")
    #expect(Spreadsheet.formatted("-0.07", format: "0.00%;(0.0%)") == "(7.0%)")
    #expect(Spreadsheet.formatted("4", format: "0\"%\"") == "4%")
    #expect(Spreadsheet.formatted("4", format: "0\"; units\"") == "4; units")
    #expect(Spreadsheet.formatted("0.04", format: "0%\" today\"") == "4% today")
}

@Test func htmlKeepsEntitySpellingsAndMergedColumns() throws {
    let source = """
    <p>Literal &amp;copy; and &amp;#8211;</p>
    <table><tr><th>One</th><th>Two</th><th>End</th></tr>
    <tr><td rowspan="2">A</td><td colspan="2">Both</td></tr>
    <tr><td>B</td><td>C</td></tr></table>
    """
    let text = try WebPage.markdown(Data(source.utf8))
    #expect(text.contains("Literal &amp;copy; and &amp;#8211;"))
    #expect(text.contains("| A   | Both |     |"))
    #expect(text.contains("|     | B    | C   |"))
    let huge = #"<table><tr><td colspan="1000000">A</td></tr></table>"#
    #expect(throws: ConversionError.self) { try WebPage.markdown(Data(huge.utf8)) }
}

@Test func literalCellsAndFencesStayLiteral() throws {
    try inScratch { root in
        let file = root.appendingPathComponent("Log.csv")
        try Data("Value,Image\n5*6*7,![x](https://example.com/image.jpg)\n".utf8).write(to: file)
        let result = try TextReader.read(file, input: .file(file)).markdown
        #expect(result.contains(#"5\*6\*7"#))
        #expect(!result.contains("![x]"))
    }
    #expect(Markdown.terminatingFence("<pre>\n```\n</pre>") == "")
    #expect(Markdown.terminatingFence("<!--\n~~~\n-->") == "")
    #expect(Markdown.terminatingFence("<pre>\n~~~\n</pre>\n\n~~~swift\ncode") == "\n~~~")
}

@Test func excelScalingAndLeapDayKeepTheDisplayedUnits() {
    #expect(Spreadsheet.formatted("12000", format: "#,##0,") == "12")
    #expect(Spreadsheet.formatted("1500000", format: "0.0,,\" M\"") == "1.5 M")
    #expect(Spreadsheet.formatted("12", format: "0\",\"") == "12,")
    #expect(Spreadsheet.formatted("60.5", format: "yyyy-mm-dd h:mm") == "1900-02-29 12:00")
}

@Test func dateOnlyFormatsStayOnTheirCalendarDayAndHalvesRoundAwayFromZero() {
    #expect(Spreadsheet.formatted("45292.999999", format: "yyyy-mm-dd") == "2024-01-01")
    #expect(Spreadsheet.formatted("2.5", format: "0") == "3")
    #expect(Spreadsheet.formatted("-2.5", format: "0") == "-3")
}

@Test func rowGroupsOrderedListWidthsAndCodeWhitespaceSurviveHTML() throws {
    let source = """
    <table><thead><tr><th rowspan="0">One</th><th>Two</th></tr></thead>
    <tbody><tr><td>A</td><td>B</td></tr></tbody></table>
    <ol start="12"><li>Outer<ul><li>Inner</li></ul></li></ol>
    <p><code>a   b</code> and <code> padded </code></p>
    """
    let text = try WebPage.markdown(Data(source.utf8))
    #expect(text.split(separator: "\n").contains("| A   | B   |"))
    #expect(text.contains("12. Outer\n    - Inner"))
    #expect(text.contains("\u{60}a   b\u{60} and \u{60}  padded  \u{60}"))
}

@Test func markdownBoundariesDoNotHideLaterHeadings() {
    let open = String(repeating: "\u{60}", count: 3)
    #expect(Markdown.terminatingFence("- \(open)txt\n  Hello\n  \(open)") == "")
    #expect(Markdown.terminatingFence("1. ~~~\n   Code\n   ~~~\n\n~~~swift\ncode") == "\n~~~")
    #expect(Markdown.terminatingFence("<!-- private") == "\n-->")
    #expect(Markdown.terminatingFence("<?= x") == "\n?>")
    #expect(Markdown.terminatingFence("<pre>xx") == "\n</pre>")
    #expect(Markdown.terminatingFence("\(open)\n<!--") == "\n\(open)")
    let label = "Link [bracket]\\"
    #expect(Markdown.link(label, "https://example.org/") == "[Link &#91;bracket&#93;&#92;](https://example.org/)")
}
