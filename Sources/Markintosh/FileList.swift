import MarkdownCore
import SwiftUI

struct FileList: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search files and text", text: $workspace.query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search files and text")
                if workspace.searching { ProgressView().controlSize(.mini) }
                if !workspace.query.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { workspace.query = "" }
                        .buttonStyle(.plain).labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 9).frame(height: 30)
            .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 12).padding(.top, 12)
            listHeader
            let rows = workspace.results
            if rows.isEmpty {
                VStack(spacing: 10) {
                    Text("No matching files").foregroundStyle(.secondary)
                    Button("Clear Search") { workspace.query = "" }.buttonStyle(.link)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(rows) { item in
                                FileRow(workspace: workspace, item: item)
                                    .id(item.id)
                                    .contextMenu { actions(item) }
                            }
                        }
                        .padding(.horizontal, 8).padding(.bottom, 8)
                    }
                    .onChange(of: workspace.selection, initial: true) { _, selected in
                        if let selected { proxy.scrollTo(selected) }
                    }
                    .onMoveCommand { direction in
                        guard let row = rows.firstIndex(where: { $0.id == workspace.selection }) else {
                            if let first = rows.first { workspace.select(first.id) }
                            return
                        }
                        if direction == .up && row > 0 { workspace.select(rows[row - 1].id) }
                        if direction == .down && row + 1 < rows.count { workspace.select(rows[row + 1].id) }
                    }
                }
            }
            Divider()
            VStack(spacing: 8) {
                HStack {
                    Text("\(workspace.checkedCount) checked").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Menu("Select") {
                        Button("Check All") { workspace.check(.all) }
                        Button("Uncheck All") { workspace.check(.none) }
                        Button("Select Unsaved") { workspace.check(.unsaved) }
                        Button("Select Only Matches") { workspace.check(.matching) }
                            .disabled(workspace.query.isEmpty || workspace.searching)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                HStack(spacing: 6) {
                    Button(action: workspace.saveSeparate) {
                        Label("Save Files…", systemImage: "folder").frame(maxWidth: .infinity)
                    }
                    .help("Save one Markdown file per checked document")
                    Menu {
                        Button("Save Combined…", action: workspace.saveCombined)
                            .disabled(workspace.discovering)
                        Button("Copy Combined", action: workspace.copyChecked)
                        Divider()
                        Button("Save Beside Originals…", action: workspace.saveBeside)
                            .disabled(!workspace.canSaveBeside)
                    } label: { Label("More Export Options", systemImage: "ellipsis") }
                    .menuIndicator(.hidden).labelStyle(.iconOnly)
                    .fixedSize().help("Combine checked files or save beside the originals")
                }
                .controlSize(.large)
                .disabled(workspace.saving || workspace.checkedCount == 0)
            }
            .padding(12)
        }
        .background(.thinMaterial)
    }

    @ViewBuilder private func actions(_ item: QueueItem) -> some View {
        if item.phase.retryable { Button("Retry") { workspace.retry(item.id) } }
        if item.input.isPDF {
            Button("Choose Pages…") { workspace.choosePages(for: item) }
                .disabled(workspace.discovering || !workspace.canChangeFiles)
        }
        if let file = item.input.file {
            Button("Show Original in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        if let url = item.savedAt {
            Button("Show Export in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Divider()
        Button("Remove from List") { workspace.remove(item.id) }.disabled(!workspace.canChangeFiles)
    }

    private var listHeader: some View {
        HStack(spacing: 8) {
            if workspace.paused {
                Text(workspace.reading == nil ? "Paused" : "Pausing after file")
            } else {
                Text("\(workspace.readyCount) of \(workspace.items.count) ready").monospacedDigit()
            }
            Spacer(minLength: 0)
            if workspace.hasPending || workspace.paused {
                Button(workspace.paused ? "Resume" : "Pause After File",
                       systemImage: workspace.paused ? "play.fill" : "pause.fill",
                       action: workspace.pauseOrResume)
                    .help(workspace.paused ? "Resume conversion" : "Pause after the current file")
            }
            if workspace.reading != nil || workspace.hasPending {
                Button("Cancel Remaining", systemImage: "stop.fill", action: workspace.cancel)
                    .help("Cancel the current and waiting files (⌘.)")
            }
            Menu {
                Button("Add Files…", action: workspace.open)
                Button("Add Folder…", action: workspace.openFolder)
                if workspace.items.contains(where: { $0.phase.retryable }) {
                    Button("Retry Unfinished") { workspace.retry() }
                }
                Divider()
                Button("Start Over…", action: workspace.reset)
            } label: { Label("File Options", systemImage: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.callout).fontWeight(.medium).foregroundStyle(.secondary)
        .padding(.horizontal, 16).frame(height: 38)
    }
}

private struct FileRow: View {
    @ObservedObject var workspace: Workspace
    let item: QueueItem

    var body: some View {
        HStack(spacing: 8) {
            if item.document != nil {
                Toggle("Include \(item.input.name) in export", isOn: Binding(
                    get: { item.checked }, set: { _ in workspace.toggleChecked(item.id) }
                )).labelsHidden().toggleStyle(.checkbox)
            } else if item.phase == .reading {
                ProgressView().controlSize(.small).frame(width: 14)
            } else {
                Image(systemName: item.phase.retryable ? "exclamationmark.circle" : "clock")
                    .foregroundStyle(.secondary).frame(width: 14)
            }
            Button { workspace.select(item.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.input.name).fontWeight(.medium).truncationMode(.middle)
                    Text(status + (item.detail.map { " · \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(workspace.selection == item.id ? [.isSelected] : [])
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(workspace.selection == item.id ? Color.indigo.opacity(0.16) : .clear,
                    in: RoundedRectangle(cornerRadius: 9))
        .help(item.input.file?.path ?? item.input.name)
    }

    private var status: String {
        switch item.phase {
        case .waiting: return "Waiting"
        case .cancelled: return "Cancelled"
        case .failed: return "Couldn’t convert"
        case .reading:
            if let progress = workspace.progress {
                return "Page \(item.input.pageNumber(progress.current - 1)) of \(item.input.pageNumber(progress.total - 1))"
            }
            return "Converting…"
        case .ready:
            if item.edited { return "Edited" }
            if item.exported { return "Saved" }
            if let doc = item.document {
                if !doc.reviewPages.isEmpty { return "Check \(doc.reviewPages.count == 1 ? "one page" : "\(doc.reviewPages.count) pages")" }
                if doc.pageRanges.count > 1 { return "\(doc.pageRanges.count) pages" }
                if doc.recognisedPages > 0 { return "Apple Vision" }
            }
            return "Ready"
        }
    }
}
