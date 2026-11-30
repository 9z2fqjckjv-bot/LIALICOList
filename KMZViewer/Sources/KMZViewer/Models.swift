import Foundation
import AppKit
import SwiftUI
import CoreLocation

enum KMLColorParser {
    /// Parses KML color format AABBGGRR (8 hex chars) or standard RRGGBB (6 hex chars)
    static func parseKMLHex(_ raw: String) -> NSColor? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        if cleaned.count == 8, let val = UInt64(cleaned, radix: 16) {
            let a = CGFloat((val >> 24) & 0xFF) / 255.0
            let b = CGFloat((val >> 16) & 0xFF) / 255.0
            let g = CGFloat((val >> 8) & 0xFF) / 255.0
            let r = CGFloat(val & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a > 0 ? a : 1.0)
        } else if cleaned.count == 6, let val = UInt64(cleaned, radix: 16) {
            let r = CGFloat((val >> 16) & 0xFF) / 255.0
            let g = CGFloat((val >> 8) & 0xFF) / 255.0
            let b = CGFloat(val & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        }
        return nil
    }

    /// Extracts embedded RRGGBB from Google My Maps style IDs such as "#icon-1899-0288D1-normal"
    static func extractColorFromStyleID(_ styleID: String?) -> NSColor? {
        guard let styleID = styleID else { return nil }
        let parts = styleID.replacingOccurrences(of: "#", with: "").split(separator: "-")
        for part in parts {
            let s = String(part)
            if s.count == 6, s.allSatisfy({ $0.isHexDigit }) {
                return parseKMLHex(s)
            }
        }
        return nil
    }

    static let fallbackPalette: [NSColor] = [
        NSColor(srgbRed: 0.90, green: 0.22, blue: 0.21, alpha: 1.0),
        NSColor(srgbRed: 0.01, green: 0.53, blue: 0.82, alpha: 1.0),
        NSColor(srgbRed: 0.49, green: 0.70, blue: 0.26, alpha: 1.0),
        NSColor(srgbRed: 0.90, green: 0.32, blue: 0.00, alpha: 1.0),
        NSColor(srgbRed: 0.61, green: 0.15, blue: 0.69, alpha: 1.0),
        NSColor(srgbRed: 0.96, green: 0.76, blue: 0.05, alpha: 1.0),
        NSColor(srgbRed: 0.47, green: 0.33, blue: 0.28, alpha: 1.0)
    ]
}

struct KMLStyle {
    var id: String
    var iconHref: String?
    var iconColor: NSColor?
    var lineColor: NSColor?
    var lineWidth: CGFloat = 2.0
    var polyColor: NSColor?
    var polyFill: Bool = true
}

struct KMLExtendedField: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let value: String
}

enum KMLGeometry {
    case point(CLLocationCoordinate2D)
    case lineString([CLLocationCoordinate2D])
    case polygon(outer: [CLLocationCoordinate2D], inner: [[CLLocationCoordinate2D]])
    case multi([KMLGeometry])

    var primaryCoordinate: CLLocationCoordinate2D? {
        switch self {
        case .point(let coord):
            return coord
        case .lineString(let coords):
            return coords.isEmpty ? nil : coords[coords.count / 2]
        case .polygon(let outer, _):
            guard !outer.isEmpty else { return nil }
            let lat = outer.map(\.latitude).reduce(0, +) / Double(outer.count)
            let lng = outer.map(\.longitude).reduce(0, +) / Double(outer.count)
            return CLLocationCoordinate2D(latitude: lat, longitude: lng)
        case .multi(let geoms):
            for g in geoms {
                if let c = g.primaryCoordinate { return c }
            }
            return nil
        }
    }

    var allCoordinates: [CLLocationCoordinate2D] {
        switch self {
        case .point(let coord):
            return [coord]
        case .lineString(let coords):
            return coords
        case .polygon(let outer, let inner):
            return outer + inner.flatMap { $0 }
        case .multi(let geoms):
            return geoms.flatMap(\.allCoordinates)
        }
    }
}

struct KMLPlacemark: Identifiable {
    let id: UUID
    var name: String
    var folderID: UUID
    var folderName: String
    var address: String?
    var rawDescription: String?
    var extendedData: [KMLExtendedField]
    var styleUrl: String?
    var resolvedColor: NSColor
    var lineWidth: CGFloat
    var polyFillColor: NSColor?
    var iconImage: NSImage?
    var geometries: [KMLGeometry]

    var coordinate: CLLocationCoordinate2D? {
        for g in geometries {
            if let c = g.primaryCoordinate { return c }
        }
        return nil
    }

    var allCoordinates: [CLLocationCoordinate2D] {
        geometries.flatMap(\.allCoordinates)
    }

    var cleanedDescription: String? {
        guard let raw = rawDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let withBreaks = raw
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        let stripped = withBreaks.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var nonEmptyExtendedData: [KMLExtendedField] {
        extendedData.filter { field in
            let v = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let k = field.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { return false }
            if k.lowercased().hasPrefix("unnamed") && v.isEmpty { return false }
            return true
        }
    }

    var subtitleSummary: String {
        if let addr = address, !addr.isEmpty {
            return addr
        }
        if let loc = extendedData.first(where: { $0.name == "所在地" || $0.name == "住所" })?.value, !loc.isEmpty {
            return loc
        }
        if let pref = extendedData.first(where: { $0.name == "都道府県" })?.value {
            let city = extendedData.first(where: { $0.name == "市区町村" })?.value ?? ""
            return pref + city
        }
        return folderName
    }

    var searchableText: String {
        var parts = [name, folderName]
        if let address = address { parts.append(address) }
        for f in extendedData where !f.value.isEmpty {
            parts.append(f.value)
        }
        if let desc = cleanedDescription { parts.append(desc) }
        return parts.joined(separator: " ").lowercased()
    }
}

struct KMLFolder: Identifiable {
    let id: UUID
    var name: String
    var placemarks: [KMLPlacemark]
    var representativeColor: NSColor
    var representativeIcon: NSImage?
}

struct KMLDocument {
    var title: String
    var description: String?
    var sourceURL: URL
    var networkLinkURL: URL?
    var folders: [KMLFolder]

    var totalPlacemarks: Int {
        folders.reduce(0) { $0 + $1.placemarks.count }
    }

    var geocodedPlacemarks: Int {
        folders.reduce(0) { acc, f in
            acc + f.placemarks.filter { $0.coordinate != nil }.count
        }
    }
}
