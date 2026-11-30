import Foundation
import AppKit
import CoreLocation

enum KMZLoaderError: LocalizedError {
    case fileNotFound(URL)
    case unzipFailed(String)
    case kmlNotFound
    case xmlParseFailed(String)
    case networkLinkFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let url):
            return "ファイルが見つかりません: \(url.path)"
        case .unzipFailed(let msg):
            return "KMZアーカイブの展開に失敗しました: \(msg)"
        case .kmlNotFound:
            return "アーカイブ内にKMLファイルが見つかりませんでした。"
        case .xmlParseFailed(let msg):
            return "KMLの解析に失敗しました: \(msg)"
        case .networkLinkFailed(let msg):
            return "NetworkLinkの取得に失敗しました: \(msg)"
        }
    }
}

final class KMZLoader {
    static func load(from fileURL: URL, statusHandler: (@Sendable (String) -> Void)? = nil) async throws -> KMLDocument {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw KMZLoaderError.fileNotFound(fileURL)
        }
        statusHandler?("ファイルを読み込み中: \(fileURL.lastPathComponent)")
        let data = try Data(contentsOf: fileURL)
        return try await loadFromData(data, sourceURL: fileURL, depth: 0, statusHandler: statusHandler)
    }

    private static func loadFromData(
        _ data: Data,
        sourceURL: URL,
        depth: Int,
        statusHandler: (@Sendable (String) -> Void)?
    ) async throws -> KMLDocument {
        let isZip = data.count >= 4 &&
            data[data.startIndex] == 0x50 &&
            data[data.startIndex + 1] == 0x4B &&
            data[data.startIndex + 2] == 0x03 &&
            data[data.startIndex + 3] == 0x04

        let kmlData: Data
        var images: [String: NSImage] = [:]

        if isZip {
            let extracted = try extractKMZData(data)
            kmlData = extracted.kmlData
            images = extracted.images
        } else {
            kmlData = data
        }

        let parser = KMLXMLParser(images: images, sourceURL: sourceURL)
        var parsed = try parser.parse(data: kmlData)

        // Follow NetworkLinks if present (up to depth 3)
        if !parsed.networkLinks.isEmpty && depth < 3 {
            for linkURL in parsed.networkLinks {
                statusHandler?("NetworkLinkを取得中: \(linkURL.host ?? linkURL.absoluteString)")
                var request = URLRequest(url: linkURL)
                request.timeoutInterval = 30
                request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) KMZViewer/1.0", forHTTPHeaderField: "User-Agent")
                let (remoteData, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw KMZLoaderError.networkLinkFailed("HTTP \(http.statusCode)")
                }
                var remoteDoc = try await loadFromData(
                    remoteData,
                    sourceURL: sourceURL,
                    depth: depth + 1,
                    statusHandler: statusHandler
                )
                remoteDoc.networkLinkURL = linkURL

                // If placemarks are missing coordinates and this is a Google My Maps NetworkLink, enrich via _pageData
                if remoteDoc.geocodedPlacemarks < remoteDoc.totalPlacemarks,
                   let mid = extractGoogleMyMapsID(from: linkURL) {
                    statusHandler?("Google マイマップから座標データを取得中 (\(remoteDoc.totalPlacemarks)件)...")
                    await enrichWithGoogleMyMapsCoordinates(document: &remoteDoc, mid: mid)
                }

                if parsed.document.folders.isEmpty {
                    if !parsed.document.title.isEmpty && remoteDoc.title.isEmpty {
                        remoteDoc.title = parsed.document.title
                    }
                    remoteDoc.sourceURL = sourceURL
                    return remoteDoc
                } else {
                    parsed.document.folders.append(contentsOf: remoteDoc.folders)
                    parsed.document.networkLinkURL = linkURL
                }
            }
        }

        // Geocode small sets of local address-only placemarks if needed
        if parsed.document.geocodedPlacemarks < parsed.document.totalPlacemarks {
            let missingCount = parsed.document.totalPlacemarks - parsed.document.geocodedPlacemarks
            if missingCount <= 40 {
                statusHandler?("住所から座標を補完中 (\(missingCount)件)...")
                await geocodeMissingAddresses(document: &parsed.document)
            }
        }

        return parsed.document
    }

    private static func extractKMZData(_ zipData: Data) throws -> (kmlData: Data, images: [String: NSImage]) {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("KMZViewer_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: tempDir)
        }

        let archiveFile = tempDir.appendingPathComponent("archive.kmz")
        let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try zipData.write(to: archiveFile)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-oq", archiveFile.path, "-d", extractDir.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()
        try proc.run()
        proc.waitUntilExit()

        if proc.terminationStatus != 0 {
            let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw KMZLoaderError.unzipFailed(errStr)
        }

        var kmlURL: URL?
        var images: [String: NSImage] = [:]
        let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "tiff", "bmp", "webp"]

        if let enumerator = fm.enumerator(at: extractDir, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let fileURL as URL in enumerator {
                let relPath = fileURL.path.replacingOccurrences(of: extractDir.path + "/", with: "")
                let ext = fileURL.pathExtension.lowercased()
                if ext == "kml" {
                    if fileURL.lastPathComponent.lowercased() == "doc.kml" || kmlURL == nil {
                        kmlURL = fileURL
                    }
                } else if imageExts.contains(ext), let img = NSImage(contentsOf: fileURL) {
                    images[relPath] = img
                    images[fileURL.lastPathComponent] = img
                }
            }
        }

        guard let targetKML = kmlURL else {
            throw KMZLoaderError.kmlNotFound
        }
        let data = try Data(contentsOf: targetKML)
        return (data, images)
    }

    private static func extractGoogleMyMapsID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), host.contains("google."),
              url.path.contains("/maps/d/"),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let mid = comps.queryItems?.first(where: { $0.name == "mid" })?.value,
              !mid.isEmpty else {
            return nil
        }
        return mid
    }

    /// Parses `_pageData` from Google My Maps viewer HTML to retrieve exact geocoded coordinates
    private static func enrichWithGoogleMyMapsCoordinates(document: inout KMLDocument, mid: String) async {
        guard let viewerURL = URL(string: "https://www.google.com/maps/d/viewer?mid=\(mid)") else { return }
        var req = URLRequest(url: viewerURL)
        req.timeoutInterval = 30
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) KMZViewer/1.0", forHTTPHeaderField: "User-Agent")

        guard let (htmlData, _) = try? await URLSession.shared.data(for: req),
              let html = String(data: htmlData, encoding: .utf8),
              let jsonStringLiteral = extractJSStringVariable(named: "_pageData", in: html),
              let literalData = jsonStringLiteral.data(using: .utf8),
              let unescaped = (try? JSONSerialization.jsonObject(with: literalData, options: [.fragmentsAllowed])) as? String,
              let innerData = unescaped.data(using: .utf8),
              let rootArray = (try? JSONSerialization.jsonObject(with: innerData, options: [])) as? [Any],
              rootArray.count > 1,
              let mapObj = rootArray[1] as? [Any],
              mapObj.count > 6,
              let layers = mapObj[6] as? [Any] else {
            return
        }

        struct LayerCoordEntry {
            let layerName: String
            let rows: [(name: String?, coord: CLLocationCoordinate2D?)]
        }

        var parsedLayers: [LayerCoordEntry] = []

        for case let layer as [Any] in layers {
            let layerName = (layer.count > 2 ? (layer[2] as? String) : nil) ?? ""
            var rowEntries: [(name: String?, coord: CLLocationCoordinate2D?)] = []

            if layer.count > 12,
               let tableContainer = layer[12] as? [Any],
               let firstTable = tableContainer.first as? [Any],
               firstTable.count > 13,
               let rowGroup = firstTable[13] as? [Any],
               let rows = rowGroup.first as? [Any] {
                for case let row as [Any] in rows {
                    var coord: CLLocationCoordinate2D?
                    if row.count > 1,
                       let geomOuter = row[1] as? [Any],
                       let geomMid = geomOuter.first as? [Any],
                       let latLng = geomMid.first as? [Any],
                       latLng.count >= 2,
                       let lat = (latLng[0] as? NSNumber)?.doubleValue,
                       let lng = (latLng[1] as? NSNumber)?.doubleValue {
                        coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
                    }

                    var itemName: String?
                    if row.count > 5,
                       let attrs = row[5] as? [Any],
                       let primaryAttr = attrs.first as? [Any],
                       primaryAttr.count > 1,
                       let valArr = primaryAttr[1] as? [Any],
                       let strVal = valArr.first as? String {
                        itemName = strVal
                    }
                    rowEntries.append((itemName, coord))
                }
            }
            parsedLayers.append(LayerCoordEntry(layerName: layerName, rows: rowEntries))
        }

        // Match layers to folders by index/name, then match placemarks by index or name
        for fIdx in document.folders.indices {
            let folderName = document.folders[fIdx].name.precomposedStringWithCanonicalMapping
            let matchedLayer: LayerCoordEntry? = {
                if fIdx < parsedLayers.count &&
                    parsedLayers[fIdx].layerName.precomposedStringWithCanonicalMapping == folderName {
                    return parsedLayers[fIdx]
                }
                return parsedLayers.first {
                    $0.layerName.precomposedStringWithCanonicalMapping == folderName
                }
            }()

            guard let layer = matchedLayer else { continue }

            // Build fallback name lookup queue
            var byName: [String: [CLLocationCoordinate2D]] = [:]
            for r in layer.rows {
                if let n = r.name?.precomposedStringWithCanonicalMapping, let c = r.coord {
                    byName[n, default: []].append(c)
                }
            }

            let exactCountMatch = (document.folders[fIdx].placemarks.count == layer.rows.count)

            for pIdx in document.folders[fIdx].placemarks.indices {
                guard document.folders[fIdx].placemarks[pIdx].coordinate == nil else { continue }
                let pmName = document.folders[fIdx].placemarks[pIdx].name.precomposedStringWithCanonicalMapping

                if exactCountMatch, let c = layer.rows[pIdx].coord {
                    document.folders[fIdx].placemarks[pIdx].geometries = [.point(c)]
                } else if var list = byName[pmName], !list.isEmpty {
                    let c = list.removeFirst()
                    byName[pmName] = list
                    document.folders[fIdx].placemarks[pIdx].geometries = [.point(c)]
                }
            }
        }
    }

    private static func extractJSStringVariable(named varName: String, in html: String) -> String? {
        guard let varRange = html.range(of: "\(varName)") else { return nil }
        var idx = varRange.upperBound
        while idx < html.endIndex && (html[idx].isWhitespace || html[idx] == "=") {
            idx = html.index(after: idx)
        }
        guard idx < html.endIndex, html[idx] == "\"" else { return nil }
        let startQuote = idx
        idx = html.index(after: idx)
        var escaped = false
        while idx < html.endIndex {
            let ch = html[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "\"" {
                let endAfterQuote = html.index(after: idx)
                return String(html[startQuote..<endAfterQuote])
            }
            idx = html.index(after: idx)
        }
        return nil
    }

    private static func geocodeMissingAddresses(document: inout KMLDocument) async {
        let geocoder = CLGeocoder()
        for fIdx in document.folders.indices {
            for pIdx in document.folders[fIdx].placemarks.indices {
                guard document.folders[fIdx].placemarks[pIdx].coordinate == nil,
                      let addr = document.folders[fIdx].placemarks[pIdx].address,
                      !addr.isEmpty else { continue }
                if let placemarks = try? await geocoder.geocodeAddressString(addr),
                   let loc = placemarks.first?.location {
                    document.folders[fIdx].placemarks[pIdx].geometries = [.point(loc.coordinate)]
                }
            }
        }
    }
}

// MARK: - KML XML Parser

private struct KMLParseOutput {
    var document: KMLDocument
    var networkLinks: [URL]
}

private final class KMLXMLParser: NSObject, XMLParserDelegate {
    private let images: [String: NSImage]
    private let sourceURL: URL

    private var elementStack: [String] = []
    private var currentText: String = ""

    private var docTitle: String = ""
    private var docDescription: String?
    private var networkLinks: [URL] = []

    // Styles
    private var styles: [String: KMLStyle] = [:]
    private var styleMaps: [String: String] = [:]
    private var currentStyle: KMLStyle?
    private var currentStyleMapID: String?
    private var currentPairKey: String?
    private var currentPairStyleUrl: String?

    // Folders
    private struct FolderBuilder {
        let id = UUID()
        var name: String = ""
        var placemarks: [RawPlacemark] = []
    }
    private struct RawPlacemark {
        var name: String = ""
        var address: String?
        var description: String?
        var styleUrl: String?
        var inlineStyle: KMLStyle?
        var extendedData: [KMLExtendedField] = []
        var geometries: [KMLGeometry] = []
    }

    private var folderStack: [FolderBuilder] = []
    private var completedFolders: [FolderBuilder] = []
    private var rootPlacemarks: [RawPlacemark] = []

    // Current Placemark
    private var currentPlacemark: RawPlacemark?
    private var currentDataFieldName: String?

    // Current Geometry
    private var inMultiGeometry = false
    private var multiGeometries: [KMLGeometry] = []
    private var inOuterBoundary = false
    private var inInnerBoundary = false
    private var currentPolygonOuter: [CLLocationCoordinate2D] = []
    private var currentPolygonInners: [[CLLocationCoordinate2D]] = []

    // NetworkLink
    private var inNetworkLink = false

    init(images: [String: NSImage], sourceURL: URL) {
        self.images = images
        self.sourceURL = sourceURL
    }

    func parse(data: Data) throws -> KMLParseOutput {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            let msg = parser.parserError?.localizedDescription ?? "Unknown XML error"
            throw KMZLoaderError.xmlParseFailed(msg)
        }

        if !rootPlacemarks.isEmpty {
            let rootFolder = FolderBuilder(
                name: docTitle.isEmpty ? "プレースマーク" : docTitle,
                placemarks: rootPlacemarks
            )
            completedFolders.insert(rootFolder, at: 0)
        }

        var builtFolders: [KMLFolder] = []
        for (idx, fb) in completedFolders.enumerated() {
            let fallbackColor = KMLColorParser.fallbackPalette[idx % KMLColorParser.fallbackPalette.count]
            let folderName = fb.name.isEmpty ? "レイヤー \(idx + 1)" : fb.name

            var builtPlacemarks: [KMLPlacemark] = []
            for rpm in fb.placemarks {
                let resolved = resolveStyle(styleUrl: rpm.styleUrl, inlineStyle: rpm.inlineStyle, fallback: fallbackColor)
                let pm = KMLPlacemark(
                    id: UUID(),
                    name: rpm.name.isEmpty ? "名称未設定" : rpm.name,
                    folderID: fb.id,
                    folderName: folderName,
                    address: rpm.address,
                    rawDescription: rpm.description,
                    extendedData: rpm.extendedData,
                    styleUrl: rpm.styleUrl,
                    resolvedColor: resolved.color,
                    lineWidth: resolved.lineWidth,
                    polyFillColor: resolved.polyColor,
                    iconImage: resolved.icon,
                    geometries: rpm.geometries
                )
                builtPlacemarks.append(pm)
            }

            let repColor = builtPlacemarks.first?.resolvedColor ?? fallbackColor
            let repIcon = builtPlacemarks.compactMap(\.iconImage).first
            builtFolders.append(
                KMLFolder(
                    id: fb.id,
                    name: folderName,
                    placemarks: builtPlacemarks,
                    representativeColor: repColor,
                    representativeIcon: repIcon
                )
            )
        }

        let finalTitle = docTitle.isEmpty ? sourceURL.deletingPathExtension().lastPathComponent : docTitle
        let doc = KMLDocument(
            title: finalTitle,
            description: docDescription,
            sourceURL: sourceURL,
            networkLinkURL: networkLinks.first,
            folders: builtFolders
        )
        return KMLParseOutput(document: doc, networkLinks: networkLinks)
    }

    private func resolveStyle(
        styleUrl: String?,
        inlineStyle: KMLStyle?,
        fallback: NSColor
    ) -> (color: NSColor, lineWidth: CGFloat, polyColor: NSColor?, icon: NSImage?) {
        var style: KMLStyle? = inlineStyle
        var targetID = styleUrl?.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")

        if let id = targetID, let mapped = styleMaps[id] {
            targetID = mapped.replacingOccurrences(of: "#", with: "")
        }
        if style == nil, let id = targetID {
            style = styles[id]
        }

        let iconImg: NSImage? = {
            guard let href = style?.iconHref else { return nil }
            if let local = images[href] { return local }
            let last = (href as NSString).lastPathComponent
            return images[last]
        }()

        let color: NSColor =
            style?.iconColor ??
            style?.lineColor ??
            KMLColorParser.extractColorFromStyleID(targetID ?? styleUrl) ??
            fallback

        let width = style?.lineWidth ?? 2.5
        let polyColor = style?.polyColor ?? color.withAlphaComponent(0.28)
        return (color, width, polyColor, iconImg)
    }

    // MARK: - XMLParserDelegate

    private func localTagName(_ raw: String) -> String {
        if let colon = raw.lastIndex(of: ":") {
            return String(raw[raw.index(after: colon)...])
        }
        return raw
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let tag = localTagName(elementName)
        elementStack.append(tag)
        currentText = ""

        switch tag {
        case "Folder":
            folderStack.append(FolderBuilder())
        case "Placemark":
            currentPlacemark = RawPlacemark()
        case "NetworkLink":
            inNetworkLink = true
        case "Style":
            let sid = attributeDict["id"] ?? UUID().uuidString
            currentStyle = KMLStyle(id: sid)
        case "StyleMap":
            currentStyleMapID = attributeDict["id"]
        case "Pair":
            currentPairKey = nil
            currentPairStyleUrl = nil
        case "Data", "SimpleData":
            currentDataFieldName = attributeDict["name"]
        case "MultiGeometry":
            inMultiGeometry = true
            multiGeometries = []
        case "Polygon":
            currentPolygonOuter = []
            currentPolygonInners = []
        case "outerBoundaryIs":
            inOuterBoundary = true
        case "innerBoundaryIs":
            inInnerBoundary = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let str = String(data: CDATABlock, encoding: .utf8) {
            currentText += str
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let tag = localTagName(elementName)
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = elementStack.dropLast().last

        switch tag {
        case "name":
            if currentPlacemark != nil && parent == "Placemark" {
                currentPlacemark?.name = text
            } else if !folderStack.isEmpty && parent == "Folder" {
                folderStack[folderStack.count - 1].name = text
            } else if parent == "Document" && docTitle.isEmpty {
                docTitle = text
            }

        case "address":
            if currentPlacemark != nil {
                currentPlacemark?.address = text
            }

        case "description":
            if currentPlacemark != nil && parent == "Placemark" {
                currentPlacemark?.description = text
            } else if parent == "Document" {
                docDescription = text
            }

        case "styleUrl":
            if currentStyleMapID != nil && elementStack.contains("Pair") {
                currentPairStyleUrl = text
            } else if currentPlacemark != nil {
                currentPlacemark?.styleUrl = text
            }

        case "key":
            if currentStyleMapID != nil && parent == "Pair" {
                currentPairKey = text
            }

        case "Pair":
            if let mapID = currentStyleMapID,
               currentPairKey == "normal",
               let sUrl = currentPairStyleUrl {
                styleMaps[mapID] = sUrl
            }
            currentPairKey = nil
            currentPairStyleUrl = nil

        case "StyleMap":
            currentStyleMapID = nil

        case "href":
            if inNetworkLink && (parent == "Link" || parent == "Url") {
                if let url = URL(string: text) {
                    networkLinks.append(url)
                }
            } else if currentStyle != nil && parent == "Icon" {
                currentStyle?.iconHref = text
            }

        case "color":
            if currentStyle != nil, let parsedColor = KMLColorParser.parseKMLHex(text) {
                if elementStack.contains("IconStyle") {
                    currentStyle?.iconColor = parsedColor
                } else if elementStack.contains("LineStyle") {
                    currentStyle?.lineColor = parsedColor
                } else if elementStack.contains("PolyStyle") {
                    currentStyle?.polyColor = parsedColor
                }
            }

        case "width":
            if currentStyle != nil && elementStack.contains("LineStyle"), let w = Double(text) {
                currentStyle?.lineWidth = CGFloat(w)
            }

        case "Style":
            if let style = currentStyle {
                if currentPlacemark != nil {
                    currentPlacemark?.inlineStyle = style
                } else {
                    styles[style.id] = style
                }
            }
            currentStyle = nil

        case "value":
            if let fieldName = currentDataFieldName, currentPlacemark != nil {
                currentPlacemark?.extendedData.append(KMLExtendedField(name: fieldName, value: text))
            }

        case "SimpleData":
            if let fieldName = currentDataFieldName, currentPlacemark != nil {
                currentPlacemark?.extendedData.append(KMLExtendedField(name: fieldName, value: text))
                currentDataFieldName = nil
            }

        case "Data":
            currentDataFieldName = nil

        case "coordinates":
            let coords = Self.parseCoordinates(text)
            if elementStack.contains("Point"), let first = coords.first {
                appendGeometry(.point(first))
            } else if elementStack.contains("LineString"), !coords.isEmpty {
                appendGeometry(.lineString(coords))
            } else if elementStack.contains("Polygon") {
                if inOuterBoundary {
                    currentPolygonOuter = coords
                } else if inInnerBoundary && !coords.isEmpty {
                    currentPolygonInners.append(coords)
                }
            }

        case "outerBoundaryIs":
            inOuterBoundary = false

        case "innerBoundaryIs":
            inInnerBoundary = false

        case "Polygon":
            if !currentPolygonOuter.isEmpty {
                appendGeometry(.polygon(outer: currentPolygonOuter, inner: currentPolygonInners))
            }
            currentPolygonOuter = []
            currentPolygonInners = []

        case "MultiGeometry":
            inMultiGeometry = false
            if !multiGeometries.isEmpty {
                currentPlacemark?.geometries.append(.multi(multiGeometries))
            }
            multiGeometries = []

        case "Placemark":
            if let pm = currentPlacemark {
                if !folderStack.isEmpty {
                    folderStack[folderStack.count - 1].placemarks.append(pm)
                } else {
                    rootPlacemarks.append(pm)
                }
            }
            currentPlacemark = nil

        case "Folder":
            if let finished = folderStack.popLast() {
                if !finished.placemarks.isEmpty {
                    completedFolders.append(finished)
                }
            }

        case "NetworkLink":
            inNetworkLink = false

        default:
            break
        }

        _ = elementStack.popLast()
        currentText = ""
    }

    private func appendGeometry(_ geom: KMLGeometry) {
        if inMultiGeometry {
            multiGeometries.append(geom)
        } else {
            currentPlacemark?.geometries.append(geom)
        }
    }

    private static func parseCoordinates(_ raw: String) -> [CLLocationCoordinate2D] {
        var result: [CLLocationCoordinate2D] = []
        let tuples = raw.components(separatedBy: .whitespacesAndNewlines)
        for tuple in tuples where !tuple.isEmpty {
            let nums = tuple.split(separator: ",")
            guard nums.count >= 2,
                  let lng = Double(nums[0]),
                  let lat = Double(nums[1]),
                  (-90.0...90.0).contains(lat),
                  (-180.0...180.0).contains(lng) else {
                continue
            }
            result.append(CLLocationCoordinate2D(latitude: lat, longitude: lng))
        }
        return result
    }
}
