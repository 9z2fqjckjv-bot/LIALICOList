(() => {
  "use strict";

  const hasHost = Boolean(window.chrome && window.chrome.webview);

  function postToHost(payload) {
    if (hasHost) {
      window.chrome.webview.postMessage(payload);
    }
  }

  // Application State
  const state = {
    document: null,
    placemarksById: new Map(),
    visibleFolderIds: new Set(),
    expandedFolderIds: new Set(),
    searchQuery: "",
    selectedPlacemarkId: null,
    isLoading: false,
    statusMessage: "準備完了",
    mapStyle: "standard",
    enableClustering: true,
    useKmzIcons: false,
  };

  // DOM References
  const el = {
    btnOpen: document.getElementById("btnOpen"),
    btnReload: document.getElementById("btnReload"),
    btnCluster: document.getElementById("btnCluster"),
    btnKmzIcons: document.getElementById("btnKmzIcons"),
    btnFitAll: document.getElementById("btnFitAll"),
    segButtons: Array.from(document.querySelectorAll(".seg-btn")),
    sidebar: document.getElementById("sidebar"),
    sidebarResizer: document.getElementById("sidebarResizer"),
    sidebarEmpty: document.getElementById("sidebarEmpty"),
    sidebarLoaded: document.getElementById("sidebarLoaded"),
    btnSidebarOpen: document.getElementById("btnSidebarOpen"),
    docTitle: document.getElementById("docTitle"),
    docLayerCount: document.getElementById("docLayerCount"),
    docPointCount: document.getElementById("docPointCount"),
    docSourceRow: document.getElementById("docSourceRow"),
    searchInput: document.getElementById("searchInput"),
    btnClearSearch: document.getElementById("btnClearSearch"),
    btnShowAll: document.getElementById("btnShowAll"),
    btnHideAll: document.getElementById("btnHideAll"),
    folderList: document.getElementById("folderList"),
    statusSpinner: document.getElementById("statusSpinner"),
    statusText: document.getElementById("statusText"),
    emptyDropOverlay: document.getElementById("emptyDropOverlay"),
    btnOverlayOpen: document.getElementById("btnOverlayOpen"),
    loadingOverlay: document.getElementById("loadingOverlay"),
    loadingMessage: document.getElementById("loadingMessage"),
    errorBanner: document.getElementById("errorBanner"),
    errorText: document.getElementById("errorText"),
    btnCloseError: document.getElementById("btnCloseError"),
    inspector: document.getElementById("inspector"),
    inspectorBadge: document.getElementById("inspectorBadge"),
    inspectorFolder: document.getElementById("inspectorFolder"),
    inspectorName: document.getElementById("inspectorName"),
    btnCloseInspector: document.getElementById("btnCloseInspector"),
    btnInspectorFocus: document.getElementById("btnInspectorFocus"),
    btnInspectorGoogleMaps: document.getElementById("btnInspectorGoogleMaps"),
    btnInspectorWinMaps: document.getElementById("btnInspectorWinMaps"),
    btnInspectorBingMaps: document.getElementById("btnInspectorBingMaps"),
    inspectorAddressBox: document.getElementById("inspectorAddressBox"),
    inspectorAddress: document.getElementById("inspectorAddress"),
    btnCopyAddress: document.getElementById("btnCopyAddress"),
    inspectorCoordRow: document.getElementById("inspectorCoordRow"),
    inspectorCoord: document.getElementById("inspectorCoord"),
    inspectorExtendedSection: document.getElementById("inspectorExtendedSection"),
    inspectorExtendedList: document.getElementById("inspectorExtendedList"),
    inspectorDescSection: document.getElementById("inspectorDescSection"),
    inspectorDesc: document.getElementById("inspectorDesc"),
    dropBorderOverlay: document.getElementById("dropBorderOverlay"),
  };

  // Leaflet Map Initialization (Japan overview matching macOS version)
  const map = L.map("map", {
    center: [36.2048, 138.2529],
    zoom: 5,
    zoomControl: true,
    preferCanvas: true,
  });
  L.control.scale({ imperial: false, position: "bottomleft" }).addTo(map);

  const tileLayers = {
    standard: L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {
      maxZoom: 19,
      attribution: "&copy; OpenStreetMap contributors",
    }),
    satellite: L.tileLayer(
      "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}",
      {
        maxZoom: 19,
        attribution: "Tiles &copy; Esri",
      }
    ),
    hybridLabels: L.tileLayer(
      "https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}",
      {
        maxZoom: 19,
        attribution: "Labels &copy; Esri",
        pane: "overlayPane",
      }
    ),
  };

  let activeBaseLayers = [];
  function applyMapStyle(style) {
    state.mapStyle = style;
    for (const layer of activeBaseLayers) {
      map.removeLayer(layer);
    }
    activeBaseLayers = [];

    if (style === "satellite") {
      tileLayers.satellite.addTo(map);
      activeBaseLayers.push(tileLayers.satellite);
    } else if (style === "hybrid") {
      tileLayers.satellite.addTo(map);
      tileLayers.hybridLabels.addTo(map);
      activeBaseLayers.push(tileLayers.satellite, tileLayers.hybridLabels);
    } else {
      tileLayers.standard.addTo(map);
      activeBaseLayers.push(tileLayers.standard);
    }

    for (const btn of el.segButtons) {
      const isActive = btn.dataset.style === style;
      btn.classList.toggle("active", isActive);
      btn.setAttribute("aria-checked", String(isActive));
    }
    syncHostState();
  }
  applyMapStyle("standard");

  // Map data layers
  const overlayGroup = L.featureGroup().addTo(map);
  let markerContainer = null;
  const markersByPlacemarkId = new Map();

  function createPinSvg(color) {
    return (
      `<svg class="kml-pin-svg" width="26" height="36" viewBox="0 0 26 36" xmlns="http://www.w3.org/2000/svg">` +
      `<path d="M13 1C6.37 1 1 6.37 1 13c0 8.5 12 21.5 12 21.5S25 21.5 25 13C25 6.37 19.63 1 13 1z" ` +
      `fill="${color}" stroke="#ffffff" stroke-width="2"/>` +
      `<circle cx="13" cy="13" r="4.8" fill="#ffffff"/>` +
      `</svg>`
    );
  }

  function createMarkerIcon(pm, isSelected) {
    if (state.useKmzIcons && pm.iconDataUri) {
      return L.divIcon({
        className: `kml-custom-icon${isSelected ? " selected" : ""}`,
        html: `<img src="${pm.iconDataUri}" alt="" />`,
        iconSize: [30, 30],
        iconAnchor: [15, 30],
      });
    }
    return L.divIcon({
      className: `kml-pin-wrapper${isSelected ? " selected" : ""}`,
      html: createPinSvg(pm.color || "#0288D1"),
      iconSize: [26, 36],
      iconAnchor: [13, 35],
    });
  }

  function getFilteredFolders() {
    if (!state.document) return [];
    const q = state.searchQuery.trim().toLowerCase();
    if (!q) return state.document.folders;

    const result = [];
    for (const folder of state.document.folders) {
      const matching = folder.placemarks.filter((pm) => pm.searchableText.includes(q));
      if (matching.length > 0) {
        result.push({ ...folder, placemarks: matching });
      }
    }
    return result;
  }

  function getVisiblePlacemarks() {
    const folders = getFilteredFolders();
    const list = [];
    for (const folder of folders) {
      if (state.visibleFolderIds.has(folder.id)) {
        for (const pm of folder.placemarks) {
          list.push(pm);
        }
      }
    }
    return list;
  }

  function rebuildMapElements() {
    overlayGroup.clearLayers();
    if (markerContainer) {
      map.removeLayer(markerContainer);
      markerContainer = null;
    }
    markersByPlacemarkId.clear();

    if (state.enableClustering && typeof L.markerClusterGroup === "function") {
      markerContainer = L.markerClusterGroup({
        showCoverageOnHover: false,
        spiderfyOnMaxZoom: true,
        zoomToBoundsOnClick: true,
        maxClusterRadius: 48,
        iconCreateFunction(cluster) {
          const count = cluster.getChildCount();
          return L.divIcon({
            className: "kml-cluster-icon",
            html: `<div class="kml-cluster-badge">${count}</div>`,
            iconSize: [34, 34],
            iconAnchor: [17, 17],
          });
        },
      });
    } else {
      markerContainer = L.featureGroup();
    }

    const visible = getVisiblePlacemarks();
    const markersToAdd = [];

    for (const pm of visible) {
      appendGeometries(pm.geometries, pm, markersToAdd);
    }

    if (typeof markerContainer.addLayers === "function") {
      markerContainer.addLayers(markersToAdd);
    } else {
      for (const m of markersToAdd) {
        markerContainer.addLayer(m);
      }
    }
    markerContainer.addTo(map);

    updateHeaderStats(visible.length);
    el.btnFitAll.disabled = visible.length === 0;
    syncHostState();
  }

  function appendGeometries(geometries, pm, markersToAdd) {
    if (!Array.isArray(geometries)) return;
    for (const g of geometries) {
      if (g.kind === "point" && g.point) {
        addPlacemarkMarker(pm, g.point, markersToAdd);
      } else if (g.kind === "lineString" && Array.isArray(g.coordinates) && g.coordinates.length > 0) {
        const line = L.polyline(g.coordinates, {
          color: pm.color || "#0288D1",
          weight: pm.lineWidth || 2.5,
          opacity: 0.9,
        });
        line.on("click", () => selectPlacemark(pm.id, false));
        overlayGroup.addLayer(line);
        if (g.primary) {
          addPlacemarkMarker(pm, g.primary, markersToAdd);
        }
      } else if (g.kind === "polygon" && Array.isArray(g.coordinates) && g.coordinates.length > 0) {
        const rings = [g.coordinates];
        if (Array.isArray(g.innerRings)) {
          for (const inner of g.innerRings) {
            if (Array.isArray(inner) && inner.length > 0) {
              rings.push(inner);
            }
          }
        }
        const poly = L.polygon(rings, {
          color: pm.color || "#0288D1",
          weight: pm.lineWidth || 2.0,
          fillColor: pm.polyFillColor || pm.color || "#0288D1",
          fillOpacity: 0.32,
        });
        poly.on("click", () => selectPlacemark(pm.id, false));
        overlayGroup.addLayer(poly);
        if (g.primary) {
          addPlacemarkMarker(pm, g.primary, markersToAdd);
        }
      } else if (g.kind === "multi" && Array.isArray(g.children)) {
        appendGeometries(g.children, pm, markersToAdd);
      }
    }
  }

  function addPlacemarkMarker(pm, latLng, markersToAdd) {
    const isSelected = state.selectedPlacemarkId === pm.id;
    const marker = L.marker(latLng, {
      icon: createMarkerIcon(pm, isSelected),
      title: pm.name,
      zIndexOffset: isSelected ? 1000 : 0,
    });
    marker.on("click", () => {
      selectPlacemark(pm.id, false);
    });
    markersToAdd.push(marker);
    if (!markersByPlacemarkId.has(pm.id)) {
      markersByPlacemarkId.set(pm.id, marker);
    }
  }

  function fitAllVisible(animated = true) {
    const bounds = L.latLngBounds([]);
    const visible = getVisiblePlacemarks();
    for (const pm of visible) {
      collectBoundsFromGeometries(pm.geometries, bounds);
    }
    if (!bounds.isValid()) return;
    map.fitBounds(bounds, {
      padding: [56, 56],
      maxZoom: 16,
      animate: animated,
    });
  }

  function collectBoundsFromGeometries(geometries, bounds) {
    if (!Array.isArray(geometries)) return;
    for (const g of geometries) {
      if (g.kind === "point" && g.point) {
        bounds.extend(g.point);
      } else if ((g.kind === "lineString" || g.kind === "polygon") && Array.isArray(g.coordinates)) {
        for (const c of g.coordinates) {
          bounds.extend(c);
        }
      } else if (g.kind === "multi" && Array.isArray(g.children)) {
        collectBoundsFromGeometries(g.children, bounds);
      }
    }
  }

  function focusPlacemark(pm) {
    if (!pm || !pm.coordinate) return;
    const targetZoom = Math.max(map.getZoom(), 15);
    map.flyTo(pm.coordinate, targetZoom, { duration: 0.45 });
  }

  function updateMarkerHighlight(prevId, nextId) {
    if (prevId && markersByPlacemarkId.has(prevId)) {
      const prevPm = state.placemarksById.get(prevId);
      const prevMarker = markersByPlacemarkId.get(prevId);
      if (prevPm && prevMarker) {
        prevMarker.setIcon(createMarkerIcon(prevPm, false));
        prevMarker.setZIndexOffset(0);
      }
    }
    if (nextId && markersByPlacemarkId.has(nextId)) {
      const nextPm = state.placemarksById.get(nextId);
      const nextMarker = markersByPlacemarkId.get(nextId);
      if (nextPm && nextMarker) {
        nextMarker.setIcon(createMarkerIcon(nextPm, true));
        nextMarker.setZIndexOffset(1000);
      }
    }
  }

  function selectPlacemark(pmId, shouldFocus) {
    const prevId = state.selectedPlacemarkId;
    if (!pmId) {
      state.selectedPlacemarkId = null;
      updateMarkerHighlight(prevId, null);
      renderInspector(null);
      updateSidebarSelection();
      return;
    }

    const pm = state.placemarksById.get(pmId);
    if (!pm) return;

    let needRebuild = false;
    if (!state.visibleFolderIds.has(pm.folderId)) {
      state.visibleFolderIds.add(pm.folderId);
      needRebuild = true;
    }

    let needSidebarRender = false;
    if (!state.expandedFolderIds.has(pm.folderId)) {
      state.expandedFolderIds.add(pm.folderId);
      needSidebarRender = true;
    }

    state.selectedPlacemarkId = pmId;

    if (needRebuild) {
      rebuildMapElements();
    } else {
      updateMarkerHighlight(prevId, pmId);
    }

    if (needSidebarRender || needRebuild) {
      renderFolderList();
    } else {
      updateSidebarSelection();
    }

    renderInspector(pm);

    // Scroll selected item into view in sidebar
    const rowEl = el.folderList.querySelector(`.pm-row[data-id="${CSS.escape(pmId)}"]`);
    if (rowEl) {
      rowEl.scrollIntoView({ block: "nearest", behavior: "smooth" });
    }

    if (shouldFocus) {
      focusPlacemark(pm);
    }
  }

  // Rendering Sidebar
  function updateHeaderStats(visibleCount) {
    if (!state.document) return;
    el.docLayerCount.textContent = `${state.document.folders.length} レイヤー`;
    el.docPointCount.textContent = `${visibleCount} / ${state.document.totalPlacemarks} 件表示`;
  }

  function renderDocumentHeader() {
    const doc = state.document;
    if (!doc) {
      el.sidebarEmpty.classList.remove("hidden");
      el.sidebarLoaded.classList.add("hidden");
      el.emptyDropOverlay.classList.remove("hidden");
      el.btnReload.disabled = true;
      return;
    }

    el.sidebarEmpty.classList.add("hidden");
    el.sidebarLoaded.classList.remove("hidden");
    el.emptyDropOverlay.classList.add("hidden");
    el.btnReload.disabled = false;

    el.docTitle.textContent = doc.title;
    el.docTitle.title = doc.title;

    el.docSourceRow.innerHTML = "";
    if (doc.networkLinkUrl) {
      el.docSourceRow.className = "doc-source network-link";
      const dot = document.createElement("span");
      dot.className = "network-dot";
      const txt = document.createElement("span");
      txt.textContent = `NetworkLink 接続済み (${doc.sourceFileName})`;
      txt.title = doc.networkLinkUrl;
      el.docSourceRow.append(dot, txt);
    } else {
      el.docSourceRow.className = "doc-source";
      el.docSourceRow.textContent = doc.sourceFileName;
      el.docSourceRow.title = doc.sourcePath;
    }
  }

  function isFolderExpanded(folderId) {
    if (state.searchQuery.trim().length > 0) return true;
    return state.expandedFolderIds.has(folderId);
  }

  function renderFolderList() {
    const folders = getFilteredFolders();
    el.folderList.innerHTML = "";

    if (folders.length === 0) {
      const empty = document.createElement("div");
      empty.className = "no-results";
      empty.textContent = state.searchQuery.trim()
        ? "検索条件に一致する地点がありません"
        : "レイヤーがありません";
      el.folderList.appendChild(empty);
      return;
    }

    const frag = document.createDocumentFragment();
    for (const folder of folders) {
      const isVisible = state.visibleFolderIds.has(folder.id);
      const expanded = isFolderExpanded(folder.id);

      const section = document.createElement("div");
      section.className = "folder-section";

      const header = document.createElement("div");
      header.className = "folder-header";

      const checkBtn = document.createElement("button");
      checkBtn.className = `folder-check${isVisible ? " checked" : ""}`;
      checkBtn.setAttribute("aria-label", `${folder.name} の表示切り替え`);
      if (isVisible) {
        checkBtn.style.backgroundColor = folder.color;
        checkBtn.textContent = "✓";
      }
      checkBtn.addEventListener("click", (ev) => {
        ev.stopPropagation();
        if (state.visibleFolderIds.has(folder.id)) {
          state.visibleFolderIds.delete(folder.id);
        } else {
          state.visibleFolderIds.add(folder.id);
        }
        renderFolderList();
        rebuildMapElements();
      });

      const toggleBtn = document.createElement("button");
      toggleBtn.className = "folder-toggle";
      toggleBtn.addEventListener("click", () => {
        if (state.expandedFolderIds.has(folder.id)) {
          state.expandedFolderIds.delete(folder.id);
        } else {
          state.expandedFolderIds.add(folder.id);
        }
        renderFolderList();
      });

      if (folder.iconDataUri) {
        const img = document.createElement("img");
        img.className = "folder-icon-img";
        img.src = folder.iconDataUri;
        img.alt = "";
        toggleBtn.appendChild(img);
      } else {
        const dot = document.createElement("span");
        dot.className = "folder-dot";
        dot.style.backgroundColor = folder.color;
        toggleBtn.appendChild(dot);
      }

      const nameSpan = document.createElement("span");
      nameSpan.className = "folder-name";
      nameSpan.textContent = folder.name;
      nameSpan.title = folder.name;

      const countSpan = document.createElement("span");
      countSpan.className = "folder-count";
      countSpan.textContent = String(folder.placemarks.length);

      const chev = document.createElement("span");
      chev.className = "folder-chevron";
      chev.textContent = expanded ? "▾" : "▸";

      toggleBtn.append(nameSpan, countSpan, chev);
      header.append(checkBtn, toggleBtn);
      section.appendChild(header);

      if (expanded) {
        const items = document.createElement("div");
        items.className = "folder-items";

        for (const pm of folder.placemarks) {
          const row = document.createElement("button");
          row.className = `pm-row${state.selectedPlacemarkId === pm.id ? " selected" : ""}`;
          row.dataset.id = pm.id;
          row.addEventListener("click", () => selectPlacemark(pm.id, true));

          const dot = document.createElement("span");
          dot.className = "pm-dot";
          dot.style.backgroundColor = pm.color;

          const textWrap = document.createElement("div");
          textWrap.className = "pm-text";

          const nameDiv = document.createElement("div");
          nameDiv.className = "pm-name";
          nameDiv.textContent = pm.name;

          const subDiv = document.createElement("div");
          subDiv.className = "pm-sub";
          subDiv.textContent = pm.subtitleSummary || pm.folderName;

          textWrap.append(nameDiv, subDiv);
          row.append(dot, textWrap);

          if (!pm.coordinate) {
            const noCoord = document.createElement("span");
            noCoord.className = "pm-no-coord";
            noCoord.title = "座標なし";
            noCoord.textContent = "⊘";
            row.appendChild(noCoord);
          }

          items.appendChild(row);
        }

        section.appendChild(items);
      }

      frag.appendChild(section);
    }

    el.folderList.appendChild(frag);
  }

  function updateSidebarSelection() {
    const rows = el.folderList.querySelectorAll(".pm-row");
    for (const row of rows) {
      row.classList.toggle("selected", row.dataset.id === state.selectedPlacemarkId);
    }
  }

  // Rendering Inspector Card
  function renderInspector(pm) {
    if (!pm) {
      el.inspector.classList.add("hidden");
      return;
    }

    el.inspector.classList.remove("hidden");
    el.inspectorBadge.innerHTML = "";
    if (pm.iconDataUri) {
      const img = document.createElement("img");
      img.src = pm.iconDataUri;
      img.alt = "";
      el.inspectorBadge.appendChild(img);
    } else {
      const dot = document.createElement("span");
      dot.className = "badge-dot";
      dot.style.backgroundColor = pm.color;
      el.inspectorBadge.appendChild(dot);
    }

    el.inspectorFolder.textContent = pm.folderName;
    el.inspectorFolder.style.color = pm.color;
    el.inspectorName.textContent = pm.name;

    const hasCoord = Array.isArray(pm.coordinate) && pm.coordinate.length === 2;
    el.btnInspectorFocus.disabled = !hasCoord;
    el.btnInspectorGoogleMaps.classList.toggle("hidden", !hasCoord);
    el.btnInspectorWinMaps.classList.toggle("hidden", !hasCoord);
    el.btnInspectorBingMaps.classList.toggle("hidden", !hasCoord);

    if (pm.address && pm.address.trim()) {
      el.inspectorAddressBox.classList.remove("hidden");
      el.inspectorAddress.textContent = pm.address;
      el.btnCopyAddress.textContent = "コピー";
    } else {
      el.inspectorAddressBox.classList.add("hidden");
    }

    if (hasCoord) {
      el.inspectorCoordRow.classList.remove("hidden");
      el.inspectorCoord.textContent = `${pm.coordinate[0].toFixed(6)}, ${pm.coordinate[1].toFixed(6)}`;
    } else {
      el.inspectorCoordRow.classList.add("hidden");
    }

    if (Array.isArray(pm.extendedData) && pm.extendedData.length > 0) {
      el.inspectorExtendedSection.classList.remove("hidden");
      el.inspectorDescSection.classList.add("hidden");
      el.inspectorExtendedList.innerHTML = "";
      for (const field of pm.extendedData) {
        const row = document.createElement("div");
        row.className = "extended-row";
        const k = document.createElement("div");
        k.className = "extended-key";
        k.textContent = field.name;
        const v = document.createElement("div");
        v.className = "extended-val";
        v.textContent = field.value;
        row.append(k, v);
        el.inspectorExtendedList.appendChild(row);
      }
    } else if (pm.cleanedDescription) {
      el.inspectorExtendedSection.classList.add("hidden");
      el.inspectorDescSection.classList.remove("hidden");
      el.inspectorDesc.textContent = pm.cleanedDescription;
    } else {
      el.inspectorExtendedSection.classList.add("hidden");
      el.inspectorDescSection.classList.add("hidden");
    }
  }

  function setLoading(isLoading, message) {
    state.isLoading = isLoading;
    if (message) {
      state.statusMessage = message;
      el.statusText.textContent = message;
      el.loadingMessage.textContent = message;
    }
    el.statusSpinner.classList.toggle("hidden", !isLoading);
    el.loadingOverlay.classList.toggle("hidden", !isLoading);
    if (isLoading) {
      el.emptyDropOverlay.classList.add("hidden");
      el.errorBanner.classList.add("hidden");
    } else if (!state.document) {
      el.emptyDropOverlay.classList.remove("hidden");
    }
  }

  function showError(message) {
    setLoading(false, "エラーが発生しました");
    el.errorText.textContent = message;
    el.errorBanner.classList.remove("hidden");
  }

  function syncHostState() {
    postToHost({
      type: "stateSync",
      mapStyle: state.mapStyle,
      enableClustering: state.enableClustering,
      useKmzIcons: state.useKmzIcons,
      hasDocument: state.document !== null,
      hasVisiblePlacemarks: getVisiblePlacemarks().length > 0,
    });
  }

  function onDocumentLoaded(doc, statusMessage) {
    state.document = doc;
    state.placemarksById.clear();
    state.visibleFolderIds = new Set();
    state.expandedFolderIds = new Set();
    state.selectedPlacemarkId = null;
    state.searchQuery = "";
    el.searchInput.value = "";
    el.btnClearSearch.classList.add("hidden");

    for (const folder of doc.folders) {
      state.visibleFolderIds.add(folder.id);
      for (const pm of folder.placemarks) {
        state.placemarksById.set(pm.id, pm);
      }
    }
    if (doc.folders.length > 0) {
      state.expandedFolderIds.add(doc.folders[0].id);
    }

    setLoading(false, statusMessage);
    renderInspector(null);
    renderDocumentHeader();
    renderFolderList();
    rebuildMapElements();
    fitAllVisible(true);
  }

  // Toolbar & UI Event Bindings
  el.btnOpen.addEventListener("click", () => postToHost({ type: "openFileDialog" }));
  el.btnSidebarOpen.addEventListener("click", () => postToHost({ type: "openFileDialog" }));
  el.btnOverlayOpen.addEventListener("click", () => postToHost({ type: "openFileDialog" }));
  el.btnReload.addEventListener("click", () => postToHost({ type: "reloadFile" }));

  for (const btn of el.segButtons) {
    btn.addEventListener("click", () => applyMapStyle(btn.dataset.style));
  }

  function setClustering(enabled) {
    state.enableClustering = Boolean(enabled);
    el.btnCluster.classList.toggle("active", state.enableClustering);
    el.btnCluster.setAttribute("aria-pressed", String(state.enableClustering));
    rebuildMapElements();
  }

  function setUseKmzIcons(enabled) {
    state.useKmzIcons = Boolean(enabled);
    el.btnKmzIcons.classList.toggle("active", state.useKmzIcons);
    el.btnKmzIcons.setAttribute("aria-pressed", String(state.useKmzIcons));
    rebuildMapElements();
  }

  el.btnCluster.addEventListener("click", () => setClustering(!state.enableClustering));
  el.btnKmzIcons.addEventListener("click", () => setUseKmzIcons(!state.useKmzIcons));
  el.btnFitAll.addEventListener("click", () => fitAllVisible(true));

  el.searchInput.addEventListener("input", () => {
    state.searchQuery = el.searchInput.value;
    el.btnClearSearch.classList.toggle("hidden", state.searchQuery.length === 0);
    renderFolderList();
    rebuildMapElements();
  });

  el.btnClearSearch.addEventListener("click", () => {
    state.searchQuery = "";
    el.searchInput.value = "";
    el.btnClearSearch.classList.add("hidden");
    renderFolderList();
    rebuildMapElements();
    el.searchInput.focus();
  });

  el.btnShowAll.addEventListener("click", () => {
    if (!state.document) return;
    state.visibleFolderIds = new Set(state.document.folders.map((f) => f.id));
    renderFolderList();
    rebuildMapElements();
  });

  el.btnHideAll.addEventListener("click", () => {
    state.visibleFolderIds.clear();
    renderFolderList();
    rebuildMapElements();
  });

  el.btnCloseError.addEventListener("click", () => el.errorBanner.classList.add("hidden"));
  el.btnCloseInspector.addEventListener("click", () => selectPlacemark(null, false));

  el.btnInspectorFocus.addEventListener("click", () => {
    const pm = state.placemarksById.get(state.selectedPlacemarkId);
    if (pm) focusPlacemark(pm);
  });

  el.btnInspectorGoogleMaps.addEventListener("click", () => {
    const pm = state.placemarksById.get(state.selectedPlacemarkId);
    if (!pm || !pm.coordinate) return;
    const url = `https://www.google.com/maps/search/?api=1&query=${pm.coordinate[0]},${pm.coordinate[1]}`;
    postToHost({ type: "openExternalUrl", url });
  });

  el.btnInspectorWinMaps.addEventListener("click", () => {
    const pm = state.placemarksById.get(state.selectedPlacemarkId);
    if (!pm || !pm.coordinate) return;
    const label = encodeURIComponent(pm.name);
    const url = `bingmaps:?collection=point.${pm.coordinate[0]}_${pm.coordinate[1]}_${label}&lvl=16`;
    postToHost({ type: "openExternalUrl", url });
  });

  el.btnInspectorBingMaps.addEventListener("click", () => {
    const pm = state.placemarksById.get(state.selectedPlacemarkId);
    if (!pm || !pm.coordinate) return;
    const label = encodeURIComponent(pm.name);
    const url = `https://www.bing.com/maps?cp=${pm.coordinate[0]}~${pm.coordinate[1]}&lvl=16&sp=point.${pm.coordinate[0]}_${pm.coordinate[1]}_${label}`;
    postToHost({ type: "openExternalUrl", url });
  });

  el.btnCopyAddress.addEventListener("click", () => {
    const pm = state.placemarksById.get(state.selectedPlacemarkId);
    if (!pm || !pm.address) return;
    postToHost({ type: "copyText", text: pm.address });
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(pm.address).catch(() => {});
    }
    el.btnCopyAddress.textContent = "コピーしました";
    setTimeout(() => {
      el.btnCopyAddress.textContent = "コピー";
    }, 1500);
  });

  // Deselect when clicking empty map background
  map.on("click", () => {
    if (state.selectedPlacemarkId) {
      selectPlacemark(null, false);
    }
  });

  // Sidebar Resizer
  let isResizing = false;
  el.sidebarResizer.addEventListener("mousedown", (e) => {
    isResizing = true;
    el.sidebarResizer.classList.add("dragging");
    e.preventDefault();
  });
  window.addEventListener("mousemove", (e) => {
    if (!isResizing) return;
    const width = Math.min(480, Math.max(260, e.clientX));
    document.documentElement.style.setProperty("--sidebar-width", `${width}px`);
    map.invalidateSize();
  });
  window.addEventListener("mouseup", () => {
    if (!isResizing) return;
    isResizing = false;
    el.sidebarResizer.classList.remove("dragging");
    map.invalidateSize();
  });

  // Keyboard shortcuts inside WebView2
  window.addEventListener("keydown", (e) => {
    if (e.ctrlKey && !e.shiftKey && e.key.toLowerCase() === "o") {
      e.preventDefault();
      postToHost({ type: "openFileDialog" });
    } else if (e.ctrlKey && !e.shiftKey && e.key.toLowerCase() === "r") {
      e.preventDefault();
      if (state.document) postToHost({ type: "reloadFile" });
    } else if (e.ctrlKey && e.shiftKey && e.key.toLowerCase() === "f") {
      e.preventDefault();
      fitAllVisible(true);
    } else if (e.key === "Escape" && state.selectedPlacemarkId) {
      selectPlacemark(null, false);
    }
  });

  // Drag and Drop support (prefers native WebView2 CoreWebView2File path via AdditionalObjects)
  let dragDepth = 0;
  window.addEventListener("dragenter", (e) => {
    e.preventDefault();
    dragDepth++;
    el.dropBorderOverlay.classList.remove("hidden");
  });
  window.addEventListener("dragover", (e) => {
    e.preventDefault();
    if (e.dataTransfer) {
      e.dataTransfer.dropEffect = "copy";
    }
  });
  window.addEventListener("dragleave", (e) => {
    e.preventDefault();
    dragDepth = Math.max(0, dragDepth - 1);
    if (dragDepth === 0) {
      el.dropBorderOverlay.classList.add("hidden");
    }
  });
  window.addEventListener("drop", (e) => {
    e.preventDefault();
    dragDepth = 0;
    el.dropBorderOverlay.classList.add("hidden");

    const files = e.dataTransfer ? Array.from(e.dataTransfer.files) : [];
    const target = files.find((f) => /\.(kmz|kml)$/i.test(f.name));
    if (!target) return;

    if (hasHost && typeof window.chrome.webview.postMessageWithAdditionalObjects === "function") {
      try {
        window.chrome.webview.postMessageWithAdditionalObjects({ type: "dropFiles" }, [target]);
        return;
      } catch {
        // Fall through to base64 transfer
      }
    }

    const reader = new FileReader();
    reader.onload = () => {
      const bytes = new Uint8Array(reader.result);
      let binary = "";
      const chunk = 0x8000;
      for (let i = 0; i < bytes.length; i += chunk) {
        binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
      }
      postToHost({
        type: "dropFileBase64",
        fileName: target.name,
        base64: btoa(binary),
      });
    };
    reader.readAsArrayBuffer(target);
  });

  // Receive messages from C# host
  if (hasHost) {
    window.chrome.webview.addEventListener("message", (event) => {
      const msg = event.data;
      if (!msg || typeof msg !== "object") return;

      switch (msg.type) {
        case "loading":
          setLoading(true, msg.message || "読み込み中...");
          break;
        case "status":
          state.statusMessage = msg.message || "";
          el.statusText.textContent = state.statusMessage;
          if (state.isLoading) {
            el.loadingMessage.textContent = state.statusMessage;
          }
          break;
        case "documentLoaded":
          onDocumentLoaded(msg.document, msg.statusMessage || "読み込み完了");
          break;
        case "error":
          showError(msg.message || "エラーが発生しました");
          break;
        case "command":
          if (msg.command === "fitAll") {
            fitAllVisible(true);
          } else if (msg.command === "setMapStyle" && typeof msg.value === "string") {
            applyMapStyle(msg.value);
          } else if (msg.command === "setClustering") {
            setClustering(Boolean(msg.value));
          } else if (msg.command === "setUseKmzIcons") {
            setUseKmzIcons(Boolean(msg.value));
          }
          break;
      }
    });
  }

  // Notify host that WebView UI is ready
  postToHost({ type: "ready" });
})();
