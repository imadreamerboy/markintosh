import MarkdownCore
import SwiftUI

struct PageReview: View {
    @ObservedObject var workspace: Workspace
    let document: Document
    let page: PageImage
    let index: Int
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var enlarged = false
    @State private var finished = false
    @State private var copied = false
    @State private var error: String?
    @State private var showCurrent = false
    @State private var changes: [SignChange] = []
    @State private var changeIndex = 0
    @State private var target = ReviewDraft.Target()

    private var original: String? {
        guard let item = workspace.current, item.document?.id == document.id,
              let range = item.pageMap?.spans[index], NSMaxRange(range) <= item.text.utf16.count else { return nil }
        return (item.text as NSString).substring(with: range)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Review page \(document.source.pageNumber(index))").font(.headline)
                Text(document.source.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                if original != nil {
                    Picker("Reading", selection: $showCurrent) {
                        Text("Current").tag(true)
                        Text("New reading").tag(false)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
            }.padding(16)
            Divider()
            HSplitView {
                ScanView(page: page, enlarged: enlarged, index: document.source.pageNumber(index) - 1)
                    .overlay(alignment: .bottomTrailing) {
                        Button(enlarged ? "Fit Page" : "Zoom In", systemImage: enlarged ? "minus.magnifyingglass" : "plus.magnifyingglass") {
                            enlarged.toggle()
                        }
                        .labelStyle(.iconOnly).padding(10)
                    }
                    .frame(minWidth: 250, maxWidth: .infinity, maxHeight: .infinity)
                Group {
                    if showCurrent, let original {
                        ScrollView {
                            Text(verbatim: original.isEmpty ? "No text on this page." : original)
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        }
                    } else if let error {
                        Text(error).multilineTextAlignment(.center).padding(20)
                    } else if !finished {
                        ProgressView("Reading the full page with Apple Vision…")
                            .font(.body).padding(12)
                    } else {
                        ReviewDraft(text: $draft, target: target)
                            .onChange(of: draft) { _, _ in
                                copied = false
                                changes = []
                                changeIndex = 0
                            }
                    }
                }
                .font(.system(size: 13, design: .monospaced))
                .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
            }
            Divider()
            if !showCurrent, changes.indices.contains(changeIndex) {
                signWarning(changes[changeIndex])
                Divider()
            }
            HStack(spacing: 10) {
                Text(hint).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(copied ? "Copied" : "Copy") {
                    workspace.copy(draft)
                    copied = draft.exactlyMatches(workspace.pasteboard.string(forType: .string))
                }
                .disabled(!finished || showCurrent || draft.isEmpty)
                Button("Use for Page") {
                    if workspace.applyPage(index, text: draft, documentID: document.id) { dismiss() }
                    else { error = "The open document has changed. Close this review and try again." }
                }
                .disabled(showCurrent || original == nil || !finished || draft.exactlyMatches(original) ||
                          draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent).tint(.indigo)
            }.padding(16)
        }
        .frame(minWidth: 650, idealWidth: 900, minHeight: 370, idealHeight: 590)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: draft) {
            guard !draft.isEmpty, let original else { return }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = try await SignChange.compare(original, draft)
                try Task.checkCancellation()
                changes = result
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
        .task {
            do {
                let text = try await Converter.readPage(document, index: index)
                guard !Task.isCancelled else { return }
                draft = text
                finished = true
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func signWarning(_ change: SignChange) -> some View {
        HStack(spacing: 12) {
            Label("Check the sign", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange).fontWeight(.medium)
            Text("\(change.before) → \(change.after)").monospacedDigit().textSelection(.enabled)
            Spacer()
            if let range = change.selection {
                Button("Show Value") {
                    target.reveal(range, in: draft)
                }
            }
            if changes.count > 1 {
                Button("Next (\(changeIndex + 1) of \(changes.count))") {
                    changeIndex = (changeIndex + 1) % changes.count
                }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var hint: String {
        if original == nil { return "Edits crossed a page break. Copy the new text to insert it manually." }
        if showCurrent { return "The current text is unchanged." }
        if finished && draft.exactlyMatches(original) { return "This matches the current text." }
        return "Check the text and numbers. You can edit the new reading before using it."
    }
}

/// Setting a SwiftUI text selection alone can leave it outside the viewport.
private struct ReviewDraft: NSViewRepresentable {
    @Binding var text: String
    let target: Target

    @MainActor
    final class Target {
        weak var editor: NSTextView?

        func reveal(_ range: NSRange, in draft: String) {
            guard let editor, editor.string.exactlyMatches(draft), Range(range, in: draft) != nil else { return }
            editor.window?.makeFirstResponder(editor)
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            text.wrappedValue = editor.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, editor) = markdownEditor(label: "New reading", size: 13, inset: NSSize(width: 10, height: 10))
        target.editor = editor
        editor.delegate = context.coordinator
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = target.editor, !editor.string.exactlyMatches(text) else { return }
        editor.string = text
    }
}
