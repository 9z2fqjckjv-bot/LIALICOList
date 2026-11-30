import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        // Check command-line file arguments
        let args = Array(CommandLine.arguments.dropFirst())
        for arg in args {
            if arg.hasPrefix("-") { continue }
            let url = URL(fileURLWithPath: arg)
            let ext = url.pathExtension.lowercased()
            if (ext == "kmz" || ext == "kml") && FileManager.default.fileExists(atPath: url.path) {
                Task { @MainActor in
                    AppViewModel.shared.openFile(url: url)
                }
                break
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        Task { @MainActor in
            AppViewModel.shared.openFile(url: first)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        Task { @MainActor in
            AppViewModel.shared.openFile(url: url)
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct KMZViewerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = AppViewModel.shared

    init() {
        // Optional headless verification mode: KMZViewer --verify <path.kmz>
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--verify"), idx + 1 < args.count {
            let fileURL = URL(fileURLWithPath: args[idx + 1])
            let sema = DispatchSemaphore(value: 0)
            Task.detached {
                var code: Int32 = 0
                do {
                    let doc = try await KMZLoader.load(from: fileURL) { msg in
                        print("[STATUS] \(msg)")
                    }
                    print("[OK] Title: \(doc.title)")
                    print("[OK] Folders: \(doc.folders.count)")
                    for f in doc.folders {
                        let withCoord = f.placemarks.filter { $0.coordinate != nil }.count
                        print("  - \(f.name): \(f.placemarks.count) placemarks (\(withCoord) with coordinates)")
                    }
                    print("[OK] Total: \(doc.geocodedPlacemarks)/\(doc.totalPlacemarks) geocoded")
                } catch {
                    fputs("[ERROR] \(error.localizedDescription)\n", stderr)
                    code = 1
                }
                sema.signal()
                Darwin.exit(code)
            }
            sema.wait()
        }
    }

    var body: some Scene {
        WindowGroup(windowTitle) {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 920, idealWidth: 1240, minHeight: 620, idealHeight: 800)
                .onOpenURL { url in
                    viewModel.openFile(url: url)
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("KMZ / KML ファイルを開く...") {
                    viewModel.openFilePanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("再読み込み") {
                    viewModel.reloadCurrentFile()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(viewModel.document == nil)
            }

            CommandMenu("表示") {
                Button("すべての地点を表示") {
                    viewModel.fitAllVisible()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(viewModel.visiblePlacemarks.isEmpty)

                Divider()

                Toggle("ピンのクラスタリング", isOn: $viewModel.enableClustering)
                Toggle("KMZ内蔵アイコンを使用", isOn: $viewModel.useKMZIcons)
            }
        }
    }

    private var windowTitle: String {
        if let doc = viewModel.document {
            return "\(doc.title) — KMZ Viewer"
        }
        return "KMZ Viewer"
    }
}
