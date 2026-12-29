import MarkdownCore
import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @State private var hovering = false

    var body: some View {
        Group {
            if workspace.items.isEmpty {
                if workspace.discovering {
                    VStack(spacing: 16) {
                        ProgressView("Looking for documents…")
                        Button("Cancel", action: workspace.cancel).keyboardShortcut(.cancelAction)
                    }
                } else { welcome }
            } else {
                VStack(spacing: 0) {
                    toolbar
                    Divider()
                    HStack(spacing: 0) {
                        if workspace.batch && !workspace.sidebarHidden {
                            FileList(workspace: workspace)
                                .frame(width: 232)
                            Divider()
                        }
                        if let item = workspace.current {
                            detail(item)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    Divider()
                    status
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if hovering && !workspace.discovering {
                RoundedRectangle(cornerRadius: 18)
                    .fill(.indigo.opacity(0.10))
                    .stroke(.indigo, lineWidth: 3)
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            workspace.openFiles(urls)
        } isTargeted: { hovering = $0 }
        .sheet(item: $workspace.pageRequest) { request in
            PagePicker(workspace: workspace, request: request)
        }
        .sheet(isPresented: $workspace.showingGuide) { QuickGuide() }
        .alert("Markintosh", isPresented: Binding(
            get: { workspace.problem != nil },
            set: { if !$0 { workspace.problem = nil } }
        )) {
            Button("OK") { workspace.problem = nil }
        } message: { Text(workspace.problem ?? "") }
        .frame(minWidth: 730, minHeight: 450)
        .onGeometryChange(for: Bool.self) { $0.size.width < 900 } action: { workspace.narrow = $0 }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer()
            PaperStack()
            Text("Drop files or a folder")
                .font(.system(size: 28, weight: .semibold))
                .padding(.top, 22)
            Text("Convert PDFs, images, Office files and text to Markdown.")
                .font(.title3).foregroundStyle(.secondary)
                .padding(.top, 8)
            HStack(spacing: 12) {
                Button(action: workspace.open) {
                    Label("Open…", systemImage: "folder").frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .keyboardShortcut(.defaultAction)
                .help("Choose files or folders (⌘O)")
                Button(action: workspace.paste) {
                    Label("Paste", systemImage: "doc.on.clipboard").frame(minWidth: 86)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Paste files or image")
                .help("Paste files or a screenshot (⌘V)")
            }
            .controlSize(.extraLarge)
            .padding(.top, 26)
            Button("Choose PDF Pages…", action: workspace.choosePDF)
                .buttonStyle(.link)
                .padding(.top, 16)
                .help("Convert part of a PDF (⌥⌘P)")
            Spacer()
            Label("Converted on your Mac", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.bottom, 22)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if workspace.batch {
                Button(workspace.sidebarHidden ? "Show Files" : "Hide Files", systemImage: "sidebar.left",
                       action: workspace.toggleSidebar)
                    .labelStyle(.iconOnly)
                    .help("Show or hide files (⌃⌘S)")
            }
            Button("Add Files", systemImage: "plus", action: workspace.open)
                .labelStyle(.iconOnly)
                .disabled(workspace.discovering || workspace.saving)
                .help("Add files or folders (⌘O)")
            if let item = workspace.current {
                Text(item.input.name).fontWeight(.medium)
                    .lineLimit(1).truncationMode(.middle)
                    .help(item.input.file?.path ?? item.input.name)
                if item.edited {
                    Circle().fill(.secondary).frame(width: 6, height: 6)
                        .accessibilityLabel("Edited").help("Unsaved edits")
                }
            }
            Spacer(minLength: 4)
            if let document = workspace.document {
                if document.source.canPreview {
                    Toggle(isOn: Binding(get: { workspace.comparing }, set: { _ in workspace.toggleOriginal() })) {
                        Label("Original", systemImage: "rectangle.split.2x1")
                    }
                    .toggleStyle(.button)
                    .help("Compare with the original (⇧⌘O)")
                    .accessibilityLabel("Compare with original")
                }
                Toggle(isOn: Binding(get: { workspace.previewing }, set: { _ in workspace.togglePreview() })) {
                    Label("Preview", systemImage: "eye")
                }
                .toggleStyle(.button)
                .help("Preview Markdown (⇧⌘P)")
                Button("Save As…", action: workspace.saveAs)
                    .disabled(workspace.saving || workspace.discovering)
                    .help("Save Markdown as a file (⌘S)")
                Button(action: workspace.copyMarkdown) { Label("Copy Markdown", systemImage: "doc.on.doc") }
                    .buttonStyle(.borderedProminent)
                    .tint(.indigo)
                    .help("Copy all Markdown (⇧⌘C)")
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 14).frame(height: 56)
    }

    @ViewBuilder private func detail(_ item: QueueItem) -> some View {
        if let document = item.document {
            HSplitView {
                if workspace.comparing {
                    OriginalView(workspace: workspace, document: document)
                        .frame(minWidth: 235, maxWidth: .infinity, maxHeight: .infinity)
                }
                MarkdownView(workspace: workspace, documentID: document.id)
                    .frame(minWidth: 235, maxWidth: .infinity, maxHeight: .infinity)
                if workspace.previewing {
                    DocumentPreview(workspace: workspace, item: item, document: document)
                        .frame(minWidth: 235, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .id(document.id)
        } else {
            VStack(spacing: 14) {
                switch item.phase {
                case .waiting:
                    Image(systemName: "clock").font(.largeTitle).foregroundStyle(.secondary)
                    Text(workspace.paused ? "Paused" : "Waiting to convert").font(.headline)
                    if workspace.paused { Button("Resume", action: workspace.pauseOrResume) }
                case .reading:
                    if !workspace.excerpt.isEmpty {
                        ScrollView {
                            Text(verbatim: workspace.excerpt)
                                .font(.system(size: 14, design: .monospaced))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(20)
                        }
                        .background(Color(nsColor: .textBackgroundColor))
                        Divider()
                    }
                    HStack(spacing: 16) {
                        if let progress = workspace.progress, progress.total > 1 {
                            ProgressView(value: Double(progress.current - 1), total: Double(progress.total)) {
                                Text("Reading page \(item.input.pageNumber(progress.current - 1)) of \(item.input.pageNumber(progress.total - 1))")
                                    .monospacedDigit()
                            }
                            .frame(maxWidth: 275)
                        } else {
                            ProgressView().controlSize(.small)
                            Text(workspace.progress?.startingVision == true ? "Reading with Apple Vision…" : "Converting…")
                                .foregroundStyle(.secondary)
                        }
                        if workspace.batch {
                            Button("Skip", action: workspace.skip).help("Cancel only this file")
                        } else {
                            if item.input.isPDF, item.input.pages == nil,
                               (workspace.progress?.total ?? 0) > 10 {
                                Button("Choose Pages…", action: workspace.chooseCurrentPDF)
                                .disabled(workspace.discovering || workspace.saving)
                            }
                            Button("Cancel", action: workspace.cancel).keyboardShortcut(.cancelAction)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, workspace.excerpt.isEmpty ? 0 : 14)
                    if workspace.progress?.startingVision == true {
                        VisionNotice().id(item.id)
                    }
                case .cancelled, .failed:
                    Image(systemName: item.phase == .cancelled ? "stop.circle" : "exclamationmark.triangle")
                        .font(.largeTitle).foregroundStyle(.secondary)
                    Text(item.phase == .cancelled ? "Conversion cancelled" : "Couldn’t convert this file")
                        .font(.headline)
                    if case .failed(let reason) = item.phase {
                        Text(reason).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .textSelection(.enabled).frame(maxWidth: 370).padding(.horizontal)
                    }
                    HStack {
                        Button("Remove") { workspace.remove(item.id) }
                        if item.input.isPDF {
                            Button("Choose Pages…", action: workspace.chooseCurrentPDF)
                                .disabled(workspace.discovering || workspace.saving)
                        }
                        Button("Retry") { workspace.retry(item.id) }.buttonStyle(.borderedProminent).tint(.indigo)
                    }
                case .ready: EmptyView()
                }
            }
        }
    }

    private var status: some View {
        HStack(spacing: 10) {
            if workspace.discovering {
                ProgressView().controlSize(.mini)
                Text("Adding files…")
                Button("Cancel", action: workspace.stopAdding).controlSize(.small)
            } else if let document = workspace.document {
                if !document.notices.isEmpty {
                    Button { workspace.problem = document.notices.joined(separator: "\n") } label: {
                        Label(document.notices[0], systemImage: "exclamationmark.triangle")
                            .lineLimit(1).truncationMode(.tail)
                    }
                    .buttonStyle(.plain)
                    .help(document.notices.joined(separator: "\n"))
                } else if document.recognisedPages > 0 {
                    Label(document.pageRanges.count > 1
                          ? "\(document.pageRanges.count) pages · \(document.recognisedPages) read with Vision"
                          : "Apple Vision · Check figures against the original.", systemImage: "text.viewfinder")
                        .lineLimit(1)
                } else if document.pageRanges.count > 1 {
                    Text("\(document.pageRanges.count) pages")
                } else { Text("Markdown") }
                if !document.reviewPages.isEmpty {
                    Button("Check Page", action: workspace.nextIssue)
                        .controlSize(.small).help("Jump to the next page to check")
                }
            } else if !workspace.excerpt.isEmpty && workspace.reading == workspace.selection {
                Label("First text · Editing available when complete", systemImage: "doc.text")
                    .lineLimit(1)
            }
            Spacer()
            if !workspace.feedback.isEmpty {
                Label(workspace.feedback, systemImage: "checkmark.circle.fill")
                    .lineLimit(1).truncationMode(.middle)
            } else if workspace.saving {
                ProgressView().controlSize(.mini)
                Text("Saving files…")
            } else if workspace.batch && workspace.sidebarHidden {
                Button("\(workspace.readyCount) of \(workspace.items.count) ready", action: workspace.toggleSidebar)
                    .buttonStyle(.link)
            } else if let file = workspace.current?.savedAt, !workspace.edited {
                Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                    Label(file.lastPathComponent, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).help("Show in Finder")
            } else if workspace.edited { Text("Edited") }
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 16).frame(height: 34)
    }
}

private struct VisionNotice: View {
    @State private var waiting = false

    var body: some View {
        Group {
            if waiting {
                Text("The first scan can take longer while macOS prepares Apple Vision.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.bottom, 12)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { waiting = true }
        }
    }
}

private struct PaperStack: View {
    var body: some View {
        ZStack {
            sheet("photo", ink: .indigo, paper: .indigo.opacity(0.15))
                .rotationEffect(.degrees(-15)).offset(x: -48, y: 8)
            sheet("tablecells", ink: .teal, paper: .teal.opacity(0.16))
                .rotationEffect(.degrees(15)).offset(x: 48, y: 8)
            VStack(alignment: .leading, spacing: 7) {
                ForEach([43.0, 37, 29], id: \.self) { width in
                    Capsule().frame(width: width, height: 4)
                }
                Image(systemName: "number").font(.system(size: 27, weight: .bold))
                    .frame(width: 45, alignment: .trailing).padding(.top, 4)
            }
            .foregroundStyle(Color(red: 0.13, green: 0.16, blue: 0.28))
            .frame(width: 82, height: 106)
            .background(.white.gradient, in: RoundedRectangle(cornerRadius: 13))
            .shadow(color: .indigo.opacity(0.2), radius: 8, y: 5)
            .rotationEffect(.degrees(3))
        }
        .frame(width: 190, height: 132)
        .accessibilityHidden(true)
    }

    private func sheet(_ symbol: String, ink: Color, paper: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 26, weight: .medium))
            .foregroundStyle(ink)
            .frame(width: 70, height: 90)
            .background(paper.gradient, in: RoundedRectangle(cornerRadius: 12))
    }
}
