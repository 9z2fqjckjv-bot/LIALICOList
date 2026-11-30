import Foundation
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import MapKit

enum MapDisplayStyle: String, CaseIterable, Identifiable {
    case standard = "標準"
    case hybrid = "ハイブリッド"
    case satellite = "航空写真"

    var id: String { rawValue }
}

@MainActor
final class AppViewModel: ObservableObject {
    static let shared = AppViewModel()

    @Published var document: KMLDocument?
    @Published var visibleFolderIDs: Set<UUID> = []
    @Published var expandedFolderIDs: Set<UUID> = []
    @Published var searchQuery: String = ""
    @Published var selectedPlacemarkID: UUID?

    @Published var isLoading: Bool = false
    @Published var statusMessage: String = ""
    @Published var errorMessage: String?

    @Published var mapStyle: MapDisplayStyle = .standard
    @Published var enableClustering: Bool = true
    @Published var useKMZIcons: Bool = false

    @Published var cameraFitTrigger: Int = 0
    @Published var focusPlacemarkTrigger: Int = 0

    private var loadTask: Task<Void, Never>?

    var filteredFolders: [KMLFolder] {
        guard let doc = document else { return [] }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return doc.folders
        }
        return doc.folders.compactMap { folder in
            let matching = folder.placemarks.filter { $0.searchableText.contains(q) }
            guard !matching.isEmpty else { return nil }
            var copy = folder
            copy.placemarks = matching
            return copy
        }
    }

    var visiblePlacemarks: [KMLPlacemark] {
        filteredFolders
            .filter { visibleFolderIDs.contains($0.id) }
            .flatMap(\.placemarks)
    }

    var selectedPlacemark: KMLPlacemark? {
        guard let id = selectedPlacemarkID, let doc = document else { return nil }
        for folder in doc.folders {
            if let found = folder.placemarks.first(where: { $0.id == id }) {
                return found
            }
        }
        return nil
    }

    func openFilePanel() {
        let panel = NSOpenPanel()
        panel.title = "KMZ / KML ファイルを開く"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        let kmzType = UTType(filenameExtension: "kmz") ?? .data
        let kmlType = UTType(filenameExtension: "kml") ?? .xml
        panel.allowedContentTypes = [kmzType, kmlType]

        if panel.runModal() == .OK, let url = panel.url {
            openFile(url: url)
        }
    }

    func reloadCurrentFile() {
        guard let url = document?.sourceURL else { return }
        openFile(url: url)
    }

    func openFile(url: URL) {
        loadTask?.cancel()
        isLoading = true
        errorMessage = nil
        statusMessage = "読み込み中: \(url.lastPathComponent)"

        loadTask = Task {
            do {
                let loadedDoc = try await KMZLoader.load(from: url) { [weak self] msg in
                    Task { @MainActor in
                        self?.statusMessage = msg
                    }
                }
                guard !Task.isCancelled else { return }
                self.document = loadedDoc
                self.visibleFolderIDs = Set(loadedDoc.folders.map(\.id))
                if let firstFolder = loadedDoc.folders.first {
                    self.expandedFolderIDs = [firstFolder.id]
                } else {
                    self.expandedFolderIDs = []
                }
                self.selectedPlacemarkID = nil
                self.isLoading = false
                self.statusMessage = "\(loadedDoc.folders.count) レイヤー・\(loadedDoc.geocodedPlacemarks)/\(loadedDoc.totalPlacemarks) 件の地点を読み込みました"
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
                self.cameraFitTrigger += 1
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                self.errorMessage = error.localizedDescription
                self.statusMessage = "エラーが発生しました"
            }
        }
    }

    func toggleFolderVisibility(_ id: UUID) {
        if visibleFolderIDs.contains(id) {
            visibleFolderIDs.remove(id)
        } else {
            visibleFolderIDs.insert(id)
        }
    }

    func setAllFoldersVisible(_ visible: Bool) {
        guard let doc = document else { return }
        if visible {
            visibleFolderIDs = Set(doc.folders.map(\.id))
        } else {
            visibleFolderIDs.removeAll()
        }
    }

    func selectAndFocusPlacemark(_ pm: KMLPlacemark) {
        if !visibleFolderIDs.contains(pm.folderID) {
            visibleFolderIDs.insert(pm.folderID)
        }
        selectedPlacemarkID = pm.id
        focusPlacemarkTrigger += 1
    }

    func fitAllVisible() {
        cameraFitTrigger += 1
    }
}
