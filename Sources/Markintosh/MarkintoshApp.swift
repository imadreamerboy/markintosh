import MarkdownCore
import SwiftUI

@main @MainActor
final class MarkintoshApp: NSObject, NSApplicationDelegate {
    private let workspace = Workspace()
    private var window: NSWindow?

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--print-markdown" {
            runCommand()
        }
        let app = NSApplication.shared
        let delegate = MarkintoshApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func runCommand() -> Never {
        Task.detached {
            do {
                var args = CommandLine.arguments.dropFirst(2)
                let reading: PDFReading
                switch args.first {
                case "--text-only": reading = .textOnly
                case "--ocr-all": reading = .vision
                default: reading = .automatic
                }
                if reading != .automatic { args = args.dropFirst() }
                guard let path = args.last, args.count == 1 || (args.count == 3 && args.first == "--pages") else {
                    throw ConversionError("Usage: Markintosh --print-markdown [--text-only | --ocr-all] [--pages 12-20] FILE")
                }
                let file = URL(fileURLWithPath: path)
                let input: Input
                if args.count == 3, let range = args.dropFirst().first {
                    input = try Input.pdfPages(range, in: file, reading: reading)
                } else if reading != .automatic {
                    let count = try await Converter.pageCount(file)
                    input = try Input.pdfPages("1-\(count)", in: file, reading: reading)
                } else {
                    input = .file(file)
                }
                let result = try await Converter.convert(input)
                if input.reading == .vision {
                    try FileHandle.standardError.write(contentsOf: Data("Vision read every selected page. Existing PDF text was ignored.\n".utf8))
                }
                for message in result.notices {
                    try FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
                }
                try FileHandle.standardOutput.write(contentsOf: Data(result.markdown.utf8))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
        dispatchMain()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        workspace.openFiles(urls)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        workspace.mayReplace() ? .terminateNow : .terminateCancel
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.makeMenu(workspace)
        let window = Self.makeWindow(workspace)
        self.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        workspace.cancel()
    }

    static func makeWindow(_ workspace: Workspace) -> NSWindow {
        let controller = NSHostingController(rootView: WorkspaceView(workspace: workspace))
        controller.sizingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.title = "Markintosh"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.contentMinSize = NSSize(width: 730, height: 450)
        window.setContentSize(NSSize(width: 980, height: 645))
        workspace.window = window
        window.delegate = workspace
        return window
    }

    static func makeMenu(_ workspace: Workspace) -> NSMenu {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let contents = NSMenu(title: title)
            item.submenu = contents
            menu.addItem(item)
            return contents
        }
        let app = submenu("Markintosh")
        app.addItem(withTitle: "About Markintosh",
                    action: #selector(NSApp.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Markintosh", action: #selector(NSApp.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Markintosh", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")

        let file = submenu("File")
        file.addItem(withTitle: "Open…", action: #selector(Workspace.open), keyEquivalent: "o").target = workspace
        let folder = file.addItem(withTitle: "Open Folder…", action: #selector(Workspace.openFolder), keyEquivalent: "o")
        folder.keyEquivalentModifierMask = [.option, .command]
        let pages = file.addItem(withTitle: "Open PDF Pages…", action: #selector(Workspace.choosePDF), keyEquivalent: "p")
        pages.target = workspace
        pages.keyEquivalentModifierMask = [.option, .command]
        file.addItem(withTitle: "Choose Pages in This PDF…", action: #selector(Workspace.chooseCurrentPDF),
                     keyEquivalent: "").target = workspace
        folder.target = workspace
        file.addItem(.separator())
        file.addItem(withTitle: "Save Markdown As…", action: #selector(Workspace.saveAs),
                     keyEquivalent: "s").target = workspace
        file.addItem(withTitle: "Save Checked Files…", action: #selector(Workspace.saveSeparate),
                     keyEquivalent: "S").target = workspace
        file.addItem(withTitle: "Save Combined…", action: #selector(Workspace.saveCombined),
                     keyEquivalent: "").target = workspace
        file.addItem(withTitle: "Save Beside Originals…", action: #selector(Workspace.saveBeside),
                     keyEquivalent: "").target = workspace
        file.addItem(.separator())
        file.addItem(withTitle: "Cancel Conversion", action: #selector(Workspace.cancel),
                     keyEquivalent: ".").target = workspace
        file.addItem(withTitle: "Reload Source", action: #selector(Workspace.reloadCurrent), keyEquivalent: "").target = workspace
        file.addItem(withTitle: "Remove from List", action: #selector(Workspace.removeCurrent),
                     keyEquivalent: "\u{08}").target = workspace
        file.addItem(withTitle: "Start Over…", action: #selector(Workspace.reset),
                     keyEquivalent: "n").target = workspace
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = submenu("Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Copy Markdown", action: #selector(Workspace.copyMarkdown),
                     keyEquivalent: "C").target = workspace
        edit.addItem(withTitle: "Copy Combined", action: #selector(Workspace.copyChecked),
                     keyEquivalent: "").target = workspace
        edit.addItem(withTitle: "Paste", action: #selector(Workspace.paste),
                     keyEquivalent: "v").target = workspace
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Find…", action: #selector(NSTextView.performFindPanelAction(_:)),
                     keyEquivalent: "f").tag = NSTextFinder.Action.showFindInterface.rawValue
        edit.addItem(withTitle: "Restore Original Markdown", action: #selector(Workspace.restore),
                     keyEquivalent: "").target = workspace

        let view = submenu("View")
        let sidebar = view.addItem(withTitle: "Hide Files", action: #selector(Workspace.toggleSidebar), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.control, .command]
        sidebar.target = workspace
        view.addItem(withTitle: "Show Original", action: #selector(Workspace.toggleOriginal),
                     keyEquivalent: "O").target = workspace
        view.addItem(withTitle: "Show Preview", action: #selector(Workspace.togglePreview),
                     keyEquivalent: "P").target = workspace
        view.addItem(withTitle: "Go to Page…", action: #selector(Workspace.jump),
                     keyEquivalent: "g").target = workspace
        view.addItem(.separator())
        view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)),
                     keyEquivalent: "f").keyEquivalentModifierMask = [.control, .command]
        let window = submenu("Window")
        window.addItem(withTitle: "Minimise", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
        let help = submenu("Help")
        help.addItem(withTitle: "Markintosh Help", action: #selector(Workspace.showGuide),
                     keyEquivalent: "?").target = workspace
        NSApp.helpMenu = help
        return menu
    }
}
