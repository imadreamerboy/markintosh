import Foundation

/// Page boundaries refer to NSTextStorage (UTF-16), including for empty
/// pages. An edit that spans a page break invalidates the map rather than
/// risking a later replacement of the wrong prose.
struct PageMap: Equatable {
    private(set) var spans: [NSRange]
    private var blanks: Set<Int>

    init(_ ranges: [NSRange]) {
        spans = ranges
        blanks = Set(ranges.indices.filter { ranges[$0].length == 0 })
    }

    mutating func record(_ oldRange: NSRange, delta: Int) -> Bool {
        guard oldRange.location >= 0, oldRange.length >= 0,
              let page = spans.indices.first(where: { i in
                  !blanks.contains(i) && spans[i].location <= oldRange.location &&
                      NSMaxRange(oldRange) <= NSMaxRange(spans[i])
              }), spans[page].length + delta >= 0 else { return false }
        spans[page].length += delta
        shift(after: page, by: delta)
        return true
    }

    /// Original empty pages have no separators of their own. Insert one
    /// on the appropriate side, leaving adjacent page contents untouched.
    mutating func replacement(for index: Int, with text: String) -> (range: NSRange, text: String)? {
        guard spans.indices.contains(index), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        let oldRange = spans[index]
        var insertion = text
        let wasBlank = blanks.remove(index) != nil
        if wasBlank {
            if index > 0 && (0..<index).contains(where: { !blanks.contains($0) }) {
                insertion = "\n\n" + text
                spans[index].location += 2
            } else if index + 1 < spans.count {
                insertion += "\n\n"
            }
        }
        spans[index].length = text.utf16.count
        if wasBlank {
            var end = NSMaxRange(spans[index])
            for i in (index + 1)..<spans.count {
                if !blanks.contains(i) { end += 2 }
                spans[i].location = end
                end += spans[i].length
            }
        } else {
            shift(after: index, by: insertion.utf16.count - oldRange.length)
        }
        return (oldRange, insertion)
    }

    private mutating func shift(after index: Int, by delta: Int) {
        for i in (index + 1)..<spans.count { spans[i].location += delta }
    }
}
