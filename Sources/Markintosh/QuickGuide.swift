import SwiftUI

struct QuickGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Using Markintosh", systemImage: "doc.text")
                .font(.title2.weight(.semibold))
            entry("Open files or a folder", "⌘O   ⌥⌘O",
                  "Drop documents or paste a screenshot with ⌘V. Finished files stay editable while the queue runs.")
            entry("Choose PDF pages", "⌥⌘P",
                  "Leave the range blank for the whole PDF. Text only skips scans. Choose OCR every page if the PDF’s existing text is wrong.")
            entry("Compare with the original", "⇧⌘O   ⌘G",
                  "Jump to a page and check names, numbers and signs. Read Page Again lets you edit a new draft before replacing that page.")
            entry("Preview and edit", "⇧⌘P   ⌘F",
                  "Preview follows your edits. Search in the editor with ⌘F and undo with ⌘Z. Copy the full Markdown with ⇧⌘C.")
            entry("Save one or several files", "⌘S   ⇧⌘S",
                  "Save the current document or the checked results. Search hides files without unchecking them. Choose Save Combined to join results.")
            HStack {
                Label("Converted on your Mac", systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 472)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func entry(_ title: String, _ keys: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(keys).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
