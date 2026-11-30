import SwiftUI
import MapKit

final class PlacemarkAnnotation: NSObject, MKAnnotation {
    let placemarkID: UUID
    let folderID: UUID
    dynamic var coordinate: CLLocationCoordinate2D
    var title: String?
    var subtitle: String?
    let tintColor: NSColor
    let iconImage: NSImage?

    init(placemark: KMLPlacemark, coordinate: CLLocationCoordinate2D) {
        self.placemarkID = placemark.id
        self.folderID = placemark.folderID
        self.coordinate = coordinate
        self.title = placemark.name
        self.subtitle = placemark.folderName
        self.tintColor = placemark.resolvedColor
        self.iconImage = placemark.iconImage
        super.init()
    }
}

final class StyledPolyline: MKPolyline {
    var strokeColor: NSColor = .systemBlue
    var lineWidth: CGFloat = 2.5
    var placemarkID: UUID?
}

final class StyledPolygon: MKPolygon {
    var strokeColor: NSColor = .systemBlue
    var fillColor: NSColor = NSColor.systemBlue.withAlphaComponent(0.25)
    var lineWidth: CGFloat = 2.0
    var placemarkID: UUID?
}

struct MapViewRepresentable: NSViewRepresentable {
    let placemarks: [KMLPlacemark]
    @Binding var selectedPlacemarkID: UUID?
    let mapStyle: MapDisplayStyle
    let enableClustering: Bool
    let useKMZIcons: Bool
    let cameraFitTrigger: Int
    let focusPlacemarkTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> MKMapView {
        let mapView = MKMapView(frame: .zero)
        mapView.delegate = context.coordinator
        mapView.showsCompass = true
        mapView.showsScale = true
        mapView.showsZoomControls = true
        mapView.isRotateEnabled = true
        mapView.isPitchEnabled = true

        // Default initial region: Japan overview
        let japanCenter = CLLocationCoordinate2D(latitude: 36.2048, longitude: 138.2529)
        let span = MKCoordinateSpan(latitudeDelta: 14.0, longitudeDelta: 14.0)
        mapView.setRegion(MKCoordinateRegion(center: japanCenter, span: span), animated: false)

        return mapView
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        context.coordinator.parent = self

        // 1. Map configuration
        applyMapStyle(mapStyle, to: mapView)

        // 2. Diff / rebuild annotations & overlays only when dataset or display options change
        let newSignature = Coordinator.DataSignature(
            ids: placemarks.map(\.id),
            enableClustering: enableClustering,
            useKMZIcons: useKMZIcons
        )

        if context.coordinator.lastSignature != newSignature {
            context.coordinator.lastSignature = newSignature
            rebuildMapElements(on: mapView, coordinator: context.coordinator)
        }

        // 3. Camera fit all trigger
        if context.coordinator.lastCameraFitTrigger != cameraFitTrigger {
            context.coordinator.lastCameraFitTrigger = cameraFitTrigger
            fitAllElements(on: mapView, animated: true)
        }

        // 4. Focus specific placemark trigger (from sidebar click)
        if context.coordinator.lastFocusTrigger != focusPlacemarkTrigger {
            context.coordinator.lastFocusTrigger = focusPlacemarkTrigger
            if let targetID = selectedPlacemarkID {
                focusOnPlacemark(id: targetID, on: mapView)
            }
        } else {
            // Sync selection state if changed externally
            syncAnnotationSelection(on: mapView, coordinator: context.coordinator)
        }
    }

    private func applyMapStyle(_ style: MapDisplayStyle, to mapView: MKMapView) {
        switch style {
        case .standard:
            let config = MKStandardMapConfiguration(elevationStyle: .realistic)
            mapView.preferredConfiguration = config
        case .hybrid:
            mapView.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .realistic)
        case .satellite:
            mapView.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .realistic)
        }
    }

    private func rebuildMapElements(on mapView: MKMapView, coordinator: Coordinator) {
        coordinator.isProgrammaticSelection = true
        defer { coordinator.isProgrammaticSelection = false }

        mapView.removeAnnotations(mapView.annotations)
        mapView.removeOverlays(mapView.overlays)

        var newAnnotations: [PlacemarkAnnotation] = []
        var newOverlays: [MKOverlay] = []

        for pm in placemarks {
            appendGeometries(pm.geometries, for: pm, annotations: &newAnnotations, overlays: &newOverlays)
        }

        mapView.addOverlays(newOverlays)
        mapView.addAnnotations(newAnnotations)
    }

    private func appendGeometries(
        _ geoms: [KMLGeometry],
        for pm: KMLPlacemark,
        annotations: inout [PlacemarkAnnotation],
        overlays: inout [MKOverlay]
    ) {
        for geom in geoms {
            switch geom {
            case .point(let coord):
                annotations.append(PlacemarkAnnotation(placemark: pm, coordinate: coord))

            case .lineString(var coords):
                guard !coords.isEmpty else { continue }
                let poly = StyledPolyline(coordinates: &coords, count: coords.count)
                poly.strokeColor = pm.resolvedColor
                poly.lineWidth = pm.lineWidth
                poly.placemarkID = pm.id
                overlays.append(poly)
                if let mid = geom.primaryCoordinate {
                    annotations.append(PlacemarkAnnotation(placemark: pm, coordinate: mid))
                }

            case .polygon(var outer, let inners):
                guard !outer.isEmpty else { continue }
                let interiorPolys: [MKPolygon] = inners.compactMap { innerCoords in
                    guard !innerCoords.isEmpty else { return nil }
                    var mutableInner = innerCoords
                    return MKPolygon(coordinates: &mutableInner, count: mutableInner.count)
                }
                let polygon = StyledPolygon(
                    coordinates: &outer,
                    count: outer.count,
                    interiorPolygons: interiorPolys.isEmpty ? nil : interiorPolys
                )
                polygon.strokeColor = pm.resolvedColor
                polygon.fillColor = pm.polyFillColor ?? pm.resolvedColor.withAlphaComponent(0.25)
                polygon.lineWidth = pm.lineWidth
                polygon.placemarkID = pm.id
                overlays.append(polygon)
                if let center = geom.primaryCoordinate {
                    annotations.append(PlacemarkAnnotation(placemark: pm, coordinate: center))
                }

            case .multi(let subGeoms):
                appendGeometries(subGeoms, for: pm, annotations: &annotations, overlays: &overlays)
            }
        }
    }

    private func fitAllElements(on mapView: MKMapView, animated: Bool) {
        var zoomRect = MKMapRect.null

        for overlay in mapView.overlays {
            zoomRect = zoomRect.union(overlay.boundingMapRect)
        }
        for annotation in mapView.annotations {
            if annotation is MKUserLocation { continue }
            let pt = MKMapPoint(annotation.coordinate)
            let rect = MKMapRect(x: pt.x - 500, y: pt.y - 500, width: 1000, height: 1000)
            zoomRect = zoomRect.union(rect)
        }

        guard !zoomRect.isNull && !zoomRect.isEmpty else { return }
        let insets = NSEdgeInsets(top: 56, left: 56, bottom: 56, right: 56)
        mapView.setVisibleMapRect(zoomRect, edgePadding: insets, animated: animated)
    }

    private func focusOnPlacemark(id: UUID, on mapView: MKMapView) {
        guard let targetAnn = mapView.annotations.compactMap({ $0 as? PlacemarkAnnotation }).first(where: { $0.placemarkID == id }) else {
            return
        }
        let targetSpanLat = min(mapView.region.span.latitudeDelta, 0.015)
        let targetSpanLng = min(mapView.region.span.longitudeDelta, 0.015)
        let region = MKCoordinateRegion(
            center: targetAnn.coordinate,
            span: MKCoordinateSpan(latitudeDelta: max(targetSpanLat, 0.004), longitudeDelta: max(targetSpanLng, 0.004))
        )
        mapView.setRegion(region, animated: true)
        mapView.selectAnnotation(targetAnn, animated: true)
    }

    private func syncAnnotationSelection(on mapView: MKMapView, coordinator: Coordinator) {
        coordinator.isProgrammaticSelection = true
        defer { coordinator.isProgrammaticSelection = false }

        guard let targetID = selectedPlacemarkID else {
            for sel in mapView.selectedAnnotations {
                mapView.deselectAnnotation(sel, animated: true)
            }
            return
        }

        let alreadySelected = mapView.selectedAnnotations
            .compactMap { $0 as? PlacemarkAnnotation }
            .contains { $0.placemarkID == targetID }
        if !alreadySelected,
           let ann = mapView.annotations.compactMap({ $0 as? PlacemarkAnnotation }).first(where: { $0.placemarkID == targetID }) {
            mapView.selectAnnotation(ann, animated: true)
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, MKMapViewDelegate {
        struct DataSignature: Equatable {
            let ids: [UUID]
            let enableClustering: Bool
            let useKMZIcons: Bool
        }

        var parent: MapViewRepresentable
        var lastSignature: DataSignature?
        var lastCameraFitTrigger: Int = -1
        var lastFocusTrigger: Int = -1
        var isProgrammaticSelection = false

        init(parent: MapViewRepresentable) {
            self.parent = parent
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let cluster = annotation as? MKClusterAnnotation {
                let id = "ClusterMarker"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: id)
                view.annotation = cluster
                view.markerTintColor = .systemIndigo
                view.glyphText = "\(cluster.memberAnnotations.count)"
                view.displayPriority = .defaultHigh
                return view
            }

            guard let pmAnn = annotation as? PlacemarkAnnotation else {
                return nil
            }

            if parent.useKMZIcons, let icon = pmAnn.iconImage {
                let id = "CustomKMZIcon"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                    ?? MKAnnotationView(annotation: pmAnn, reuseIdentifier: id)
                view.annotation = pmAnn
                let resized = NSImage(size: NSSize(width: 30, height: 30))
                resized.lockFocus()
                icon.draw(in: NSRect(x: 0, y: 0, width: 30, height: 30))
                resized.unlockFocus()
                view.image = resized
                view.centerOffset = CGPoint(x: 0, y: -15)
                view.canShowCallout = true
                view.clusteringIdentifier = parent.enableClustering ? "kml_pin" : nil
                return view
            } else {
                let id = "ColoredMarker"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView)
                    ?? MKMarkerAnnotationView(annotation: pmAnn, reuseIdentifier: id)
                view.annotation = pmAnn
                view.markerTintColor = pmAnn.tintColor
                view.titleVisibility = .adaptive
                view.subtitleVisibility = .adaptive
                view.canShowCallout = false
                view.clusteringIdentifier = parent.enableClustering ? "kml_pin" : nil
                return view
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let line = overlay as? StyledPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = line.strokeColor
                r.lineWidth = line.lineWidth
                return r
            } else if let poly = overlay as? StyledPolygon {
                let r = MKPolygonRenderer(polygon: poly)
                r.strokeColor = poly.strokeColor
                r.fillColor = poly.fillColor
                r.lineWidth = poly.lineWidth
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let cluster = view.annotation as? MKClusterAnnotation {
                mapView.deselectAnnotation(cluster, animated: false)
                var rect = MKMapRect.null
                for member in cluster.memberAnnotations {
                    let pt = MKMapPoint(member.coordinate)
                    rect = rect.union(MKMapRect(x: pt.x - 250, y: pt.y - 250, width: 500, height: 500))
                }
                let insets = NSEdgeInsets(top: 60, left: 60, bottom: 60, right: 60)
                mapView.setVisibleMapRect(rect, edgePadding: insets, animated: true)
                return
            }

            guard !isProgrammaticSelection else { return }
            if let pmAnn = view.annotation as? PlacemarkAnnotation {
                DispatchQueue.main.async {
                    self.parent.selectedPlacemarkID = pmAnn.placemarkID
                }
            }
        }

        func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
            guard !isProgrammaticSelection else { return }
            if let pmAnn = view.annotation as? PlacemarkAnnotation,
               parent.selectedPlacemarkID == pmAnn.placemarkID {
                DispatchQueue.main.async {
                    if self.parent.selectedPlacemarkID == pmAnn.placemarkID {
                        self.parent.selectedPlacemarkID = nil
                    }
                }
            }
        }
    }
}
