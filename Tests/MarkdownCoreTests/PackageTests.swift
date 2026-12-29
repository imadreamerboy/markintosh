import Foundation
import Testing
import ZIPFoundation
@testable import MarkdownCore

private func make(_ url: URL, _ parts: [String: String]) throws {
    let archive = try Archive(url: url, accessMode: .create)
    for (name, value) in parts {
        let bytes = Data(value.utf8)
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(bytes.count),
                             compressionMethod: .deflate) { position, count in
            let begin = Int(position)
            return bytes.subdata(in: begin..<(begin + count))
        }
    }
}

@Test func workbookHonoursRelationshipOrderAndDisplaysStoredValues() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Book.xlsx")
        try make(url, [
            "xl/workbook.xml": """
            <workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>
            <sheet name="Pier" r:id="r2"/><sheet name="Bay" r:id="r1"/>
            </sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <Relationships>
            <Relationship Id="r1" Target="/xl/worksheets/first.xml" Type="urn:doc/worksheet"/>
            <Relationship Id="r2" Target="worksheets/second.xml" Type="urn:doc/worksheet"/>
            </Relationships>
            """,
            "xl/worksheets/first.xml": """
            <worksheet><sheetData><row><c r="A1"><f>C4*2</f><v>45.5</v></c></row></sheetData></worksheet>
            """,
            "xl/worksheets/second.xml": """
            <worksheet><sheetData><row><c r="A1" t="s"><v>0</v></c>
            <c r="C1" s="1"><v>-0.08</v></c></row></sheetData></worksheet>
            """,
            "xl/sharedStrings.xml": "<sst><si><r><t>00</t></r><r><t>127</t></r></si></sst>",
            "xl/styles.xml": "<styleSheet><cellXfs><xf numFmtId=\"0\"/><xf numFmtId=\"9\"/></cellXfs></styleSheet>",
        ])
        let result = try PackageReader.read(url, input: .file(url))
        #expect(result.markdown.hasPrefix("## Pier"))
        #expect(result.markdown.contains("| 00127 |     | -8% |"))
        #expect(result.markdown.contains("45.5"))
        #expect(!result.markdown.contains("C4*2"))
    }
}

@Test func wordPreservesHeadingsLinksAndTableEscapes() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Report.docx")
        try make(url, [
            "word/document.xml": """
            <w:document xmlns:w="urn:word" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><w:body>
            <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr>
            <w:r><w:t>Málaga</w:t></w:r></w:p>
            <w:p><w:hyperlink r:id="r1"><w:r><w:t>Field notes</w:t></w:r></w:hyperlink></w:p>
            <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Salt|fresh</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
            <w:p><w:del><w:r><w:delText>Deleted text</w:delText></w:r></w:del></w:p>
            </w:body></w:document>
            """,
            "word/_rels/document.xml.rels": """
            <Relationships><Relationship Id="r1" Type="urn:doc/hyperlink"
            Target="https://example.org/notes" TargetMode="External"/></Relationships>
            """,
        ])
        let md = try PackageReader.read(url, input: .file(url)).markdown
        #expect(md.contains("## Málaga"))
        #expect(md.contains("[Field notes](https://example.org/notes)"))
        #expect(md.contains("Salt\\|fresh"))
        #expect(!md.contains("Deleted text"))
    }
}

@Test func powerpointUsesPresentationOrderInsteadOfFilenames() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Deck.pptx")
        func slide(_ title: String) -> String {
            "<sld><cSld><spTree><sp><ph type=\"title\"/><txBody><p><r><t>\(title)</t></r></p></txBody></sp></spTree></cSld></sld>"
        }
        try make(url, [
            "ppt/presentation.xml": """
            <presentation xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sldIdLst>
            <sldId id="239" r:id="b"/><sldId id="267" r:id="a"/>
            </sldIdLst></presentation>
            """,
            "ppt/_rels/presentation.xml.rels": """
            <Relationships><Relationship Id="a" Type="urn:doc/slide" Target="slides/slide1.xml"/>
            <Relationship Id="b" Type="urn:doc/slide" Target="slides/slide2.xml"/></Relationships>
            """,
            "ppt/slides/slide2.xml": slide("Opening"),
            "ppt/slides/slide1.xml": slide("End"),
        ])
        #expect(try PackageReader.read(url, input: .file(url)).markdown == "## Opening\n\n## End")
    }
}

@Test func veryLargeOpenDocumentRepeatsAreBounded() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Giant.ods")
        try make(url, ["content.xml": """
        <doc><body><spreadsheet><table><table-row number-rows-repeated="1000000000">
        <table-cell><p>Keep</p></table-cell></table-row></table></spreadsheet></body></doc>
        """])
        #expect(throws: ConversionError.self) { try PackageReader.read(url, input: .file(url)) }
    }
}

@Test func corruptArchiveIsNotPresentedAsAPlainTextConversion() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Broken.docx")
        try Data("Not a word package".utf8).write(to: url)
        #expect(throws: ConversionError.self) { try Parts(url) }
    }
}

@Test func openDocumentKeepsStoredValuesAndExcludesCommentBodies() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Rows.ods")
        try make(url, ["content.xml": """
        <doc><body><spreadsheet><table><table-row>
        <table-cell><p>First <annotation><creator>Reviewer</creator><p>Private</p></annotation>word</p></table-cell>
        <table-cell value-type="date" date-value="2026-03-19"/>
        <table-cell value-type="boolean" boolean-value="true"/>
        <table-cell value-type="time" time-value="PT12H"/>
        <table-cell value-type="string" string-value="Last"/>
        <table-cell value-type="float" value="0.5"><p>50%</p></table-cell>
        </table-row></table></spreadsheet></body></doc>
        """])
        let result = try PackageReader.read(url, input: .file(url)).markdown
        #expect(!result.contains("Private") && !result.contains("Reviewer"))
        #expect(result.contains("First word | 2026-03-19 | true | PT12H | Last | 50%"))
    }
}

@Test func excelDoesNotInventValuesForUncachedFormulaTypes() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Formula.xlsx")
        try make(url, [
            "xl/workbook.xml": """
            <workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Area" r:id="w"/></sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <Relationships><Relationship Id="w" Target="sheet.xml" Type="urn:doc/worksheet"/></Relationships>
            """,
            "xl/sheet.xml": """
            <worksheet><sheetData><row><c t="b"><f>1=1</f></c><c t="str"><f>B3</f></c>
            <c t="b"><f>B1</f><v>0</v></c><c t="str"><f>B2</f><v>text</v></c></row></sheetData></worksheet>
            """,
        ])
        let result = try PackageReader.read(url, input: .file(url))
        #expect(result.markdown.contains("| =1=1 | =B3 | FALSE | text |"))
        #expect(result.notices.contains { $0.contains("without saved results") })
    }
}

@Test func wordLimitsMergedTableCellsBeforeExpansion() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Merged.docx")
        let row = "<tr><tc><tcPr><gridSpan val=\"512\"/></tcPr><p><r><t>Section</t></r></p></tc></tr>"
        let invalid = row.replacingOccurrences(of: "512", with: "513")
        try make(url, ["word/document.xml": """
        <document><body><tbl>\(row)\(invalid)\(String(repeating: "<tr/>", count: 488))</tbl></body></document>
        """])
        do {
            _ = try PackageReader.read(url, input: .file(url))
            Issue.record("Expanded a 512 by 490 merged table")
        } catch let problem as ConversionError {
            #expect(problem.message.contains("250,000 cells"))
        }
    }
}

@Test func sheetsKeepGapsAndEmptyCachedFormulaValues() throws {
    try inScratch { root in
        let book = root.appendingPathComponent("Rows.xlsx")
        try make(book, [
            "xl/workbook.xml": #"<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Pier" r:id="w"/></sheets></workbook>"#,
            "xl/_rels/workbook.xml.rels": #"<Relationships><Relationship Id="w" Type="urn:doc/worksheet" Target="sheet.xml"/></Relationships>"#,
            "xl/sheet.xml": """
            <worksheet><sheetData>
            <row r="2"><c r="A2" t="str"><v>Log</v></c></row>
            <row r="4"><c r="A4" t="str"><f>IF(A2="Log","","Other")</f><v/></c>
            <c r="B4" t="str"><v>5*6*7</v></c></row>
            </sheetData></worksheet>
            """,
        ])
        let result = try PackageReader.read(book, input: .file(book))
        #expect(!result.markdown.contains("IF("))
        #expect(result.notices.isEmpty)
        let rows = result.markdown.split(separator: "\n").filter { $0.hasPrefix("|") }
        #expect(rows.count == 4)
        #expect(rows.last?.contains(#"5\*6\*7"#) == true)

        let ods = root.appendingPathComponent("Rows.ods")
        try make(ods, ["content.xml": """
        <doc><body><spreadsheet><table>
        <table-row><table-cell><p>First</p></table-cell></table-row>
        <table-row number-rows-repeated="2"><table-cell/></table-row>
        <table-row><table-cell><p>Last</p></table-cell></table-row>
        <table-row number-rows-repeated="1048572"><table-cell/></table-row>
        </table></spreadsheet></body></doc>
        """])
        let table = try PackageReader.read(ods, input: .file(ods)).markdown
        #expect(table.split(separator: "\n").count == 5)
    }
}

@Test func slidesUsePhysicalColumnsForMergedCells() throws {
    try inScratch { root in
        let deck = root.appendingPathComponent("Report.pptx")
        func cell(_ text: String, _ attr: String = "") -> String {
            "<tc \(attr)><txBody><p><r><t>\(text)</t></r></p></txBody></tc>"
        }
        try make(deck, [
            "ppt/presentation.xml": #"<presentation xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sldIdLst><sldId id="239" r:id="s"/></sldIdLst></presentation>"#,
            "ppt/_rels/presentation.xml.rels": #"<Relationships><Relationship Id="s" Type="urn:doc/slide" Target="slides/slide1.xml"/></Relationships>"#,
            "ppt/slides/slide1.xml": """
            <sld><cSld><spTree><graphicFrame><graphic><tbl><tblGrid><gridCol/><gridCol/><gridCol/></tblGrid>
            <tr>\(cell("A", #"gridSpan="2""#))\(cell("Covered", #"hMerge="1""#))\(cell("C"))</tr>
            <tr>\(cell("1"))\(cell("2"))\(cell("3"))</tr>
            </tbl></graphic></graphicFrame></spTree></cSld></sld>
            """,
        ])
        let text = try PackageReader.read(deck, input: .file(deck)).markdown
        #expect(text.contains("| A   |     | C   |"))
        #expect(!text.contains("Covered"))
        #expect(text.contains("| 1   | 2   | 3   |"))
    }
}

@Test func mixedWordListLevelsRetainTheirOwnMarkers() throws {
    try inScratch { root in
        func item(_ value: String, _ depth: Int) -> String {
            "<p><pPr><numPr><ilvl val=\"\(depth)\"/><numId val=\"2\"/></numPr></pPr><r><t>\(value)</t></r></p>"
        }
        let url = root.appendingPathComponent("List.docx")
        try make(url, [
            "word/document.xml": "<document><body>" + item("Parent", 0) + item("Child", 1) + item("Next", 0) + "</body></document>",
            "word/numbering.xml": """
            <numbering><abstractNum abstractNumId="7">
            <lvl ilvl="0"><numFmt val="decimal"/></lvl><lvl ilvl="1"><numFmt val="bullet"/></lvl>
            </abstractNum><num numId="2"><abstractNumId val="7"/></num></numbering>
            """,
        ])
        let result = try PackageReader.read(url, input: .file(url))
        #expect(result.markdown == "1. Parent\n   - Child\n1. Next")
    }
}

@Test func relationshipsUseTheNamespaceAndSharedFormulasKeepTheirCells() throws {
    try inScratch { root in
        let book = root.appendingPathComponent("Shared.xlsx")
        try make(book, [
            "xl/workbook.xml": """
            <workbook xmlns:link="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
            <sheets><sheet id="42" name="West" link:id="a"/></sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <Relationships><Relationship Id="a" Type="urn:doc/worksheet" Target="sheet.xml"/></Relationships>
            """,
            "xl/sheet.xml": """
            <worksheet><sheetData>
            <row><c><v>5</v></c><c><f t="shared" si="0">A1*2</f><v>10</v></c></row>
            <row><c><v>7</v></c><c><f t="shared" si="0"/></c><c><v>42</v></c></row>
            </sheetData></worksheet>
            """,
        ])
        let result = try PackageReader.read(book, input: .file(book))
        #expect(result.markdown.contains("| 7   |     | 42  |"))
        #expect(result.notices.contains { $0.contains("Shared formulas") })
        #expect(!result.markdown.contains("14"))
    }
}

@Test func wordKeepsLiteralMarkupStyledBreaksAndLeadingTableOffsets() throws {
    try inScratch { root in
        let url = root.appendingPathComponent("Table.docx")
        try make(url, ["word/document.xml": """
        <document><body>
        <p><r><t>&lt;img src="https://example.org"&gt;![x](https://example.org)</t></r>
        <r><rPr><b/></rPr><br/><tab/><t>Second</t><tab/></r>
        <r><t>Last</t></r></p>
        <tbl><tr><tc><p><r><t>One</t></r></p></tc><tc><p><r><t>Two</t></r></p></tc></tr>
        <tr><trPr><gridBefore val="1"/></trPr><tc><p><r><t>8</t></r></p></tc></tr></tbl>
        </body></document>
        """])
        let text = try PackageReader.read(url, input: .file(url)).markdown
        #expect(text.contains("&lt;img src="))
        #expect(!text.contains("![x]"))
        #expect(text.contains("\n\t**Second**\tLast"))
        #expect(text.contains("|     | 8   |"))
    }
}

@Test func explicitOpenDocumentSpacesPreserveCountsWithinTheTextLimit() throws {
    try inScratch { root in
        for n in [3, Int.max] {
            let url = root.appendingPathComponent("Spaces-\(n).odt")
            try make(url, ["content.xml": """
            <doc xmlns:text="urn:test"><body><text><p>First<text:s text:c="\(n)"/>Last</p></text></body></doc>
            """])
            if n == 3 {
                #expect(try PackageReader.read(url, input: .file(url)).markdown == "First   Last")
            } else {
                #expect(throws: ConversionError.self) { try PackageReader.read(url, input: .file(url)) }
            }
        }
    }
}
