import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MapKit

struct ContentView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var isDropTargeted = false

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 280, ideal: 330, max: 440)
        } detail: {
            ZStack(alignment: .trailing) {
                MapViewRepresentable(
                    placemarks: viewModel.visiblePlacemarks,
                    selectedPlacemarkID: $viewModel.selectedPlacemarkID,
                    mapStyle: viewModel.mapStyle,
                    enableClustering: viewModel.enableClustering,
                    useKMZIcons: viewModel.useKMZIcons,
                    cameraFitTrigger: viewModel.cameraFitTrigger,
                    focusPlacemarkTrigger: viewModel.focusPlacemarkTrigger
                )
                .ignoresSafeArea(edges: .bottom)

                if viewModel.document == nil && !viewModel.isLoading {
                    emptyDropOverlay
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if viewModel.isLoading {
                    loadingOverlay
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if let err = viewModel.errorMessage {
                    VStack {
                        errorBanner(err)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                }

                if let selected = viewModel.selectedPlacemark {
                    PlacemarkInspectorView(placemark: selected) {
                        viewModel.selectedPlacemarkID = nil
                    } onFocus: {
                        viewModel.selectAndFocusPlacemark(selected)
                    }
                    .frame(width: 350)
                    .padding(14)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: viewModel.selectedPlacemarkID)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    viewModel.openFilePanel()
                } label: {
                    Label("ファイルを開く", systemImage: "folder")
                }
                .help("KMZ / KML ファイルを開く (⌘O)")

                if viewModel.document != nil {
                    Button {
                        viewModel.reloadCurrentFile()
                    } label: {
                        Label("再読み込み", systemImage: "arrow.clockwise")
                    }
                    .help("現在のファイルを再読み込み (⌘R)")
                }
            }

            ToolbarItemGroup(placement: .principal) {
                Picker("地図スタイル", selection: $viewModel.mapStyle) {
                    ForEach(MapDisplayStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $viewModel.enableClustering) {
                    Label("クラスタ", systemImage: "circle.grid.cross")
                }
                .toggleStyle(.button)
                .help("近接ピンのクラスタリング表示を切り替え")

                Toggle(isOn: $viewModel.useKMZIcons) {
                    Label("KMZアイコン", systemImage: "mappin.circle")
                }
                .toggleStyle(.button)
                .help("KMZ内蔵アイコン画像と標準カラーピンを切り替え")

                Button {
                    viewModel.fitAllVisible()
                } label: {
                    Label("全体を表示", systemImage: "viewfinder")
                }
                .disabled(viewModel.visiblePlacemarks.isEmpty)
                .help("表示中のすべての地点が収まるようにズーム")
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor, lineWidth: 4)
                    .background(Color.accentColor.opacity(0.08))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            if let doc = viewModel.document {
                documentSummaryHeader(doc)
                Divider()
                searchBar
                Divider()
                layerToolbar(doc)
                Divider()
                folderAndPlacemarkList
            } else {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: "globe.asia.australia.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(.secondary)
                    Text("ファイルが選択されていません")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Button("KMZ / KML を開く...") {
                        viewModel.openFilePanel()
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                }
                .padding()
            }

            Divider()
            HStack(spacing: 6) {
                if viewModel.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
                Text(viewModel.statusMessage.isEmpty ? "準備完了" : viewModel.statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }

    private func documentSummaryHeader(_ doc: KMLDocument) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "map.fill")
                    .foregroundStyle(Color.accentColor)
                Text(doc.title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
            }

            HStack(spacing: 8) {
                Label("\(doc.folders.count) レイヤー", systemImage: "square.3.layers.3d")
                Text("•")
                Label("\(viewModel.visiblePlacemarks.count) / \(doc.totalPlacemarks) 件表示", systemImage: "mappin.and.ellipse")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if doc.networkLinkURL != nil {
                HStack(spacing: 4) {
                    Image(systemName: "link.circle.fill")
                        .foregroundStyle(.blue)
                    Text("NetworkLink 接続済み (\(doc.sourceURL.lastPathComponent))")
                        .lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else {
                Text(doc.sourceURL.lastPathComponent)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(12)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("施設名・住所・種別で検索...", text: $viewModel.searchQuery)
                .textFieldStyle(.plain)
            if !viewModel.searchQuery.isEmpty {
                Button {
                    viewModel.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func layerToolbar(_ doc: KMLDocument) -> some View {
        HStack {
            Text("レイヤー一覧")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button("すべて表示") {
                viewModel.setAllFoldersVisible(true)
            }
            .buttonStyle(.link)
            .font(.caption)

            Text("·").foregroundStyle(.tertiary)

            Button("すべて非表示") {
                viewModel.setAllFoldersVisible(false)
            }
            .buttonStyle(.link)
            .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var folderAndPlacemarkList: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(viewModel.filteredFolders) { folder in
                    Section {
                        if isFolderExpanded(folder.id) {
                            ForEach(folder.placemarks) { pm in
                                placemarkRow(pm)
                                    .id(pm.id)
                            }
                        }
                    } header: {
                        folderHeaderRow(folder)
                    }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: viewModel.selectedPlacemarkID) { _, newID in
                guard let id = newID else { return }
                if let pm = viewModel.selectedPlacemark, !viewModel.expandedFolderIDs.contains(pm.folderID) {
                    viewModel.expandedFolderIDs.insert(pm.folderID)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    withAnimation {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    private func isFolderExpanded(_ id: UUID) -> Bool {
        if !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return viewModel.expandedFolderIDs.contains(id)
    }

    private func folderHeaderRow(_ folder: KMLFolder) -> some View {
        let isVisible = viewModel.visibleFolderIDs.contains(folder.id)
        let isExpanded = isFolderExpanded(folder.id)

        return HStack(spacing: 8) {
            Button {
                viewModel.toggleFolderVisibility(folder.id)
            } label: {
                Image(systemName: isVisible ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isVisible ? Color(nsColor: folder.representativeColor) : .secondary)
                    .font(.system(size: 14))
            }
            .buttonStyle(.plain)

            Button {
                if viewModel.expandedFolderIDs.contains(folder.id) {
                    viewModel.expandedFolderIDs.remove(folder.id)
                } else {
                    viewModel.expandedFolderIDs.insert(folder.id)
                }
            } label: {
                HStack(spacing: 6) {
                    if let icon = folder.representativeIcon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 16, height: 16)
                    } else {
                        Circle()
                            .fill(Color(nsColor: folder.representativeColor))
                            .frame(width: 10, height: 10)
                    }

                    Text(folder.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer()

                    Text("\(folder.placemarks.count)")
                        .font(.caption2.monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())

                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 3)
    }

    private func placemarkRow(_ pm: KMLPlacemark) -> some View {
        let isSelected = viewModel.selectedPlacemarkID == pm.id
        return Button {
            viewModel.selectAndFocusPlacemark(pm)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(Color(nsColor: pm.resolvedColor))
                    .frame(width: 8, height: 8)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 2) {
                    Text(pm.name)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.accentColor : .primary)
                        .lineLimit(1)

                    Text(pm.subtitleSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)

                if pm.coordinate == nil {
                    Image(systemName: "location.slash")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .help("座標なし")
                }
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Overlays

    private var emptyDropOverlay: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.zipper")
                .font(.system(size: 44))
                .foregroundStyle(Color.accentColor)
            Text("KMZ / KML ファイルをここにドロップ")
                .font(.title3.weight(.semibold))
            Text("Google Earth / Google マイマップの KMZ (NetworkLink 対応) および KML を表示できます")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                viewModel.openFilePanel()
            } label: {
                Label("ファイルを選択して開く...", systemImage: "folder")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(32)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(radius: 12)
    }

    private var loadingOverlay: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text(viewModel.statusMessage)
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(radius: 10)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(message)
                .font(.callout)
            Spacer()
            Button {
                viewModel.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(radius: 6)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
            let ext = url.pathExtension.lowercased()
            guard ext == "kmz" || ext == "kml" else { return }
            Task { @MainActor in
                viewModel.openFile(url: url)
            }
        }
        return true
    }
}

// MARK: - Detail Inspector Card

struct PlacemarkInspectorView: View {
    let placemark: KMLPlacemark
    let onClose: () -> Void
    let onFocus: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(alignment: .top, spacing: 10) {
                if let icon = placemark.iconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                } else {
                    Circle()
                        .fill(Color(nsColor: placemark.resolvedColor))
                        .frame(width: 16, height: 16)
                        .padding(.top, 4)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(placemark.folderName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(nsColor: placemark.resolvedColor))
                    Text(placemark.name)
                        .font(.headline)
                        .textSelection(.enabled)
                }

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Action buttons
                    HStack(spacing: 8) {
                        Button(action: onFocus) {
                            Label("ズーム", systemImage: "scope")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        if let coord = placemark.coordinate {
                            Button {
                                openInAppleMaps(coord: coord, name: placemark.name)
                            } label: {
                                Label("Appleマップ", systemImage: "map")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button {
                                openInGoogleMaps(coord: coord, query: placemark.name)
                            } label: {
                                Label("Googleマップ", systemImage: "safari")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    // Address & Coordinates
                    if let addr = placemark.address, !addr.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("住所")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(addr, forType: .string)
                                } label: {
                                    Label("コピー", systemImage: "doc.on.doc")
                                        .font(.caption2)
                                }
                                .buttonStyle(.link)
                            }
                            Text(addr)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if let coord = placemark.coordinate {
                        HStack {
                            Image(systemName: "location.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.6f, %.6f", coord.latitude, coord.longitude))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            Spacer()
                        }
                    }

                    // Extended Data fields
                    if !placemark.nonEmptyExtendedData.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("詳細情報")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            VStack(spacing: 0) {
                                ForEach(Array(placemark.nonEmptyExtendedData.enumerated()), id: \.element.id) { idx, field in
                                    HStack(alignment: .top, spacing: 10) {
                                        Text(field.name)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 92, alignment: .leading)
                                        Text(field.value)
                                            .font(.callout)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.vertical, 7)
                                    .padding(.horizontal, 10)
                                    if idx < placemark.nonEmptyExtendedData.count - 1 {
                                        Divider()
                                    }
                                }
                            }
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    } else if let desc = placemark.cleanedDescription {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("説明")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(desc)
                                .font(.callout)
                                .textSelection(.enabled)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                .padding(14)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 4)
    }

    private func openInAppleMaps(coord: CLLocationCoordinate2D, name: String) {
        let placemark = MKPlacemark(coordinate: coord)
        let mapItem = MKMapItem(placemark: placemark)
        mapItem.name = name
        mapItem.openInMaps()
    }

    private func openInGoogleMaps(coord: CLLocationCoordinate2D, query: String) {
        var comps = URLComponents(string: "https://www.google.com/maps/search/")!
        comps.queryItems = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "query", value: "\(coord.latitude),\(coord.longitude)")
        ]
        if let url = comps.url {
            NSWorkspace.shared.open(url)
        }
    }
}
