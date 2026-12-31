import SwiftUI
import WebKit

/// Bundled MapLibre GL JS map (same page/assets as Android) in a
/// WKWebView. The bundled Map folder is served through a custom
/// appmap:// URL scheme handler (not file://), so the page has a real
/// origin and MapLibre can fetch style.json and start its worker.
/// Tile/TileJSON/glyph requests to the known tile hosts are rewritten
/// by the page's transformRequest to appmap://map/tiles/<encoded URL>
/// and served by TileStore (offline cache/areas, else fetch-through).
/// Native -> JS uses the page's window.* API; JS -> native goes
/// through the window.AndroidMap shim injected into index.html, which
/// posts to the "iosMap" script message handler.
struct TrailMapView: UIViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator,
                                                name: "iosMap")
        configuration.setURLSchemeHandler(MapSchemeHandler(),
                                          forURLScheme: "appmap")
        configuration.applicationNameForUserAgent = "AlHamapaApp/0.3.0"
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        let pageBackground = UIColor(red: 0.933, green: 0.945,
                                     blue: 0.918, alpha: 1) // #EEF1EA
        webView.backgroundColor = pageBackground
        webView.scrollView.backgroundColor = pageBackground
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.webView = webView
        // Relative references in the page (maplibre-gl.js/css,
        // rtl-text-source.js, style.json, rtl-text.js) resolve against
        // appmap://map/ and are served from the bundled Map folder by
        // MapSchemeHandler; rewritten tile requests resolve to
        // appmap://map/tiles/… and are served by TileStore, which
        // fetches https itself (no ATS exception needed).
        if let indexURL = URL(string: "appmap://map/index.html") {
            webView.load(URLRequest(url: indexURL))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.pushState(from: model)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController
            .removeScriptMessageHandler(forName: "iosMap")
        webView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler,
                             WKNavigationDelegate {
        private let model: AppModel
        weak var webView: WKWebView?
        private var pageReady = false
        private var pendingJS: [String] = []

        // Last pushed values, to avoid JS spam on every SwiftUI update.
        private var lastTrailId: String?
        private var lastPinsSignature: String?
        private var lastDirectionSignature: String?
        private var lastBaseMode: MapBaseMode?
        private var lastManualRotation: Bool?
        private var lastHeadingUp: Bool?
        private var lastOrientationBearing: Double?
        private var lastStateSignature: String?
        private var lastPlacesSignature: String?
        private var lastKeyPointsSignature: String?
        private var lastRecordedTrackSignature: String?
        private var lastTrailColorSignature: String?
        private var lastRecenterCounter = 0
        private var lastFitCounter = 0
        private var lastResetNorthCounter = 0
        private var lastSearchPinCounter = 0
        private var languagePushed = false

        init(model: AppModel) {
            self.model = model
            super.init()
        }

        // MARK: JS evaluation

        private func evaluate(_ js: String) {
            guard let webView else { return }
            if !pageReady {
                pendingJS.append(js)
                return
            }
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        private func flushPending() {
            let queued = pendingJS
            pendingJS = []
            for js in queued {
                webView?.evaluateJavaScript(js, completionHandler: nil)
            }
        }

        private static func quoted(_ string: String) -> String {
            guard let data = try? JSONSerialization.data(
                    withJSONObject: [string]),
                  let text = String(data: data, encoding: .utf8),
                  text.count >= 2 else { return "\"\"" }
            return String(text.dropFirst().dropLast())
        }

        // MARK: Push model state to the page

        func pushState(from model: AppModel) {
            if !languagePushed {
                languagePushed = true
                evaluate("window.setUiLanguage(\(L10n.isHebrew ? "true" : "false"))")
                evaluate("window.setMapLanguage(\(Self.quoted(L10n.isHebrew ? "he" : "en")))")
            }

            if lastTrailId != model.activeTrailId {
                lastTrailId = model.activeTrailId
                lastPinsSignature = nil
                lastDirectionSignature = nil
                // Per-trail overlays re-push for the new trail below.
                lastPlacesSignature = nil
                lastKeyPointsSignature = nil
                lastRecordedTrackSignature = nil
                lastTrailColorSignature = nil
                evaluate("window.setTrail(\(Self.quoted(model.geometry.geoJSONString())))")
                if !model.monitoring, let bounds = model.geometry.bounds {
                    evaluate(String(
                        format: "window.fitTrailBounds(%.6f,%.6f,%.6f,%.6f)",
                        bounds.minLat, bounds.minLon, bounds.maxLat, bounds.maxLon))
                }
            }

            if lastBaseMode != model.settings.baseMode {
                lastBaseMode = model.settings.baseMode
                evaluate("window.setBaseMode(\(Self.quoted(model.settings.baseMode.rawValue)))")
            }

            let manualRotation = !model.monitoring
            if lastManualRotation != manualRotation {
                lastManualRotation = manualRotation
                evaluate("window.setManualRotation(\(manualRotation ? "true" : "false"))")
            }

            // Route pins
            let pinsSignature = model.routePoints
                .map { "\($0.lat),\($0.lon),\($0.name)" }
                .joined(separator: "|") + "#" + model.activeTrailId
            if lastPinsSignature != pinsSignature {
                lastPinsSignature = pinsSignature
                evaluate("window.setRoutePoints(\(Self.quoted(routePinsJSON())))")
            }

            // Route direction arrows (computed segment path)
            let directionSignature = model.computedRoute
                .map { "\(model.activeTrailId):\($0.totalM):\($0.points.count)" } ?? "none"
            if lastDirectionSignature != directionSignature {
                lastDirectionSignature = directionSignature
                let geoJSON: String
                if let route = model.computedRoute {
                    geoJSON = TrailGeometry.lineGeoJSONString(coords: route.path.coords)
                } else {
                    geoJSON = "{\"type\":\"FeatureCollection\",\"features\":[]}"
                }
                evaluate("window.setRouteDirection(\(Self.quoted(geoJSON)))")
            }

            // Phase 2a overlays. Empty string from the model means
            // clear; setKeyPoints/setRecordedTrack JSON.parse their
            // argument, so clear is sent as "[]" (setPlaces would
            // accept "" too, but "[]" is uniform and explicit).
            let placesJSON = model.placesJSON.isEmpty ? "[]" : model.placesJSON
            let placesLang = L10n.isHebrew ? "he" : "en"
            let placesSignature = placesJSON + "#" + placesLang
            if lastPlacesSignature != placesSignature {
                lastPlacesSignature = placesSignature
                evaluate("window.setPlaces(\(Self.quoted(placesJSON)),"
                         + "\(Self.quoted(placesLang)))")
            }

            let keyPointsJSON = model.keyPointsJSON.isEmpty
                ? "[]" : model.keyPointsJSON
            if lastKeyPointsSignature != keyPointsJSON {
                lastKeyPointsSignature = keyPointsJSON
                evaluate("window.setKeyPoints(\(Self.quoted(keyPointsJSON)))")
            }

            let recordedTrackJSON = model.recordedTrackJSON.isEmpty
                ? "[]" : model.recordedTrackJSON
            if lastRecordedTrackSignature != recordedTrackJSON {
                lastRecordedTrackSignature = recordedTrackJSON
                evaluate("window.setRecordedTrack("
                         + "\(Self.quoted(recordedTrackJSON)))")
            }

            // Per-trail colour; the JS side ignores a non-#rrggbb
            // value, so an empty model value simply leaves the
            // page's current colour until a real one is pushed.
            if lastTrailColorSignature != model.trailColorHex {
                lastTrailColorSignature = model.trailColorHex
                evaluate("window.setTrailColor("
                         + "\(Self.quoted(model.trailColorHex)))")
            }

            // User state (position, deviation line, accuracy)
            if model.hasFix, let fix = model.fixCoord,
               let nearest = model.nearestCoord {
                let signature = String(
                    format: "%.6f,%.6f,%.6f,%.6f,%.0f,%.0f,%d,%@,%.0f",
                    fix.lat, fix.lon, nearest.lat, nearest.lon,
                    model.deviationM, model.accuracyM,
                    model.status.rawValue,
                    model.gpsSearching ? "searching" : "ok",
                    model.lastRawAccuracyM)
                if lastStateSignature != signature {
                    lastStateSignature = signature
                    evaluate(String(
                        format: "window.setState(%.6f,%.6f,%.6f,%.6f,%.1f,%.1f,%d,%@,%.1f)",
                        fix.lat, fix.lon, nearest.lat, nearest.lon,
                        max(0, model.accuracyM),
                        model.deviationM.isNaN ? 0 : model.deviationM,
                        model.status.rawValue,
                        model.gpsSearching ? "true" : "false",
                        max(0, model.lastRawAccuracyM)))
                }
            }

            // Orientation (north-up / heading-up)
            let headingUp = model.settings.headingUp
            let bearing = model.orientationBearing
            let bearingChanged: Bool
            if let bearing, let last = lastOrientationBearing {
                bearingChanged = abs(TrailMath.relativeBearingDeg(
                    bearing: bearing, heading: last)) > 2
            } else {
                bearingChanged = bearing != nil
            }
            if lastHeadingUp != headingUp || (headingUp && bearingChanged) {
                let animate = lastHeadingUp != headingUp
                lastHeadingUp = headingUp
                lastOrientationBearing = bearing
                let bearingJS = bearing.map { String(format: "%.1f", $0) } ?? "null"
                evaluate("window.setMapOrientation(\(headingUp ? "true" : "false"),"
                         + "\(bearingJS),\(animate ? "true" : "false"))")
            }

            if lastRecenterCounter != model.recenterCounter {
                lastRecenterCounter = model.recenterCounter
                evaluate("window.recenter()")
            }
            if lastFitCounter != model.fitTrailCounter {
                lastFitCounter = model.fitTrailCounter
                if let bounds = model.geometry.bounds {
                    evaluate(String(
                        format: "window.fitTrailBounds(%.6f,%.6f,%.6f,%.6f)",
                        bounds.minLat, bounds.minLon, bounds.maxLat, bounds.maxLon))
                }
            }
            if lastSearchPinCounter != model.searchPinCounter {
                lastSearchPinCounter = model.searchPinCounter
                if let pin = model.searchPin {
                    evaluate(String(
                        format: "window.setSearchPin(%.6f,%.6f,%@)",
                        pin.lat, pin.lon, Self.quoted(pin.name)))
                } else {
                    evaluate("window.clearSearchPin()")
                }
            }
            if lastResetNorthCounter != model.resetNorthCounter {
                lastResetNorthCounter = model.resetNorthCounter
                evaluate("window.resetNorth()")
            }
        }

        private func routePinsJSON() -> String {
            let points = model.routePoints
            var array: [[String: Any]] = []
            for (index, point) in points.enumerated() {
                let nearest = model.geometry.nearest(to: point.coord)
                let projected = nearest.point ?? point.coord
                let isEnd = index == points.count - 1 && points.count > 1
                let kind = index == 0 ? "start" : (isEnd ? "end" : "mid")
                let color = index == 0 ? "#2e7d32" : (isEnd ? "#ffffff" : "#1565c0")
                array.append([
                    "index": index,
                    "lat": projected.lat,
                    "lon": projected.lon,
                    "projLat": projected.lat,
                    "projLon": projected.lon,
                    "exact": false,
                    "label": L10n.pointDisplayName(point, index: index,
                                                   count: points.count),
                    "color": color,
                    "kind": kind,
                    "num": (index == 0 || isEnd) ? "" : String(index),
                ])
            }
            guard let data = try? JSONSerialization.data(withJSONObject: array),
                  let text = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return text
        }

        // MARK: JS -> native messages

        nonisolated func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            let lat = (body["lat"] as? NSNumber)?.doubleValue
            let lon = (body["lon"] as? NSNumber)?.doubleValue
            let follow = (body["follow"] as? NSNumber)?.boolValue
            let bearing = (body["bearing"] as? NSNumber)?.doubleValue
            // Place/key-point ids arrive as strings (the shim coerces
            // with String(id)); tolerate a numeric id anyway.
            let tapId = (body["id"] as? String)
                ?? (body["id"] as? NSNumber).map { "\($0)" }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case "onMapReady":
                    self.pageReady = true
                    self.flushPending()
                    // Re-push everything once the page can receive it.
                    self.lastTrailId = nil
                    self.lastPinsSignature = nil
                    self.lastDirectionSignature = nil
                    self.lastBaseMode = nil
                    self.lastManualRotation = nil
                    self.lastHeadingUp = nil
                    self.lastStateSignature = nil
                    self.lastPlacesSignature = nil
                    self.lastKeyPointsSignature = nil
                    self.lastRecordedTrackSignature = nil
                    self.lastTrailColorSignature = nil
                    self.languagePushed = false
                    self.pushState(from: self.model)
                case "onMapTap":
                    if let lat, let lon {
                        self.model.mapTapped(lat: lat, lon: lon)
                    }
                case "onFollowChanged":
                    if let follow {
                        self.model.followChanged(follow)
                    }
                case "onMapBearing":
                    if let bearing {
                        self.model.mapBearingChanged(bearing)
                    }
                case "onTopoTilesError":
                    self.model.tileError(topo: true)
                case "onSatelliteTilesError":
                    self.model.tileError(topo: false)
                case "onPlaceTap":
                    if let tapId {
                        self.model.placeTapped(id: tapId)
                    }
                case "onKeyPointTap":
                    if let tapId {
                        self.model.keyPointTapped(id: tapId)
                    }
                default:
                    // onRoutePointTap / onMapCenter: no action yet.
                    break
                }
            }
        }

        // The map page never navigates. Allow only the bundled
        // appmap:// load (and about:blank); block anything else.
        // Tile/glyph loads are subresources, not navigations.
        nonisolated func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let scheme = navigationAction.request.url?.scheme
            if scheme == "appmap" || scheme == "about" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }
}

/// Serves appmap:// URLs for the map page:
///   - appmap://map/<file>: the bundled Map folder (only the known
///     map files; anything else fails). This gives the page a real
///     origin (unlike file://), which MapLibre needs to fetch
///     style.json and run its worker in WKWebView.
///   - appmap://map/tiles/<percent-encoded original URL>: tile /
///     TileJSON / glyph requests rewritten by the page's
///     transformRequest, served asynchronously by TileStore
///     (offline cache/areas first, else fetch-through). Same host as
///     the page, so the requests stay same-origin.
///
/// WKURLSchemeTask lifecycle: after WebKit calls stop, calling
/// didReceive/didFinish/didFailWithError crashes. Tile loads are
/// async, so each in-flight tile task is wrapped in a TileTaskBox
/// whose lock serializes delivery against stop: stop marks the box
/// stopped (and cancels the fetch) under the lock, delivery checks
/// the flag and calls the task methods while holding the lock, so
/// no delivery can start after stop has returned. Handler callbacks
/// arrive on arbitrary queues; all shared state is lock-guarded,
/// hence `@unchecked Sendable`.
final class MapSchemeHandler: NSObject, WKURLSchemeHandler,
                              @unchecked Sendable {
    private static let mimeTypes: [String: String] = [
        "index.html": "text/html",
        "style.json": "application/json",
        "maplibre-gl.js": "text/javascript",
        "maplibre-gl.css": "text/css",
        "rtl-text.js": "text/javascript",
        "rtl-text-source.js": "text/javascript",
        "LICENSE-maplibre.txt": "text/plain",
        "LICENSE-rtl-text.md": "text/plain",
    ]

    private let lock = NSLock()
    private var tileTasks: [ObjectIdentifier: TileTaskBox] = [:]

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let requestURL = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let encodedPath = URLComponents(url: requestURL,
                                        resolvingAgainstBaseURL: false)?
            .percentEncodedPath ?? requestURL.path
        if encodedPath.hasPrefix("/tiles/") {
            startTileTask(urlSchemeTask, requestURL: requestURL,
                          encodedPath: encodedPath)
        } else {
            serveBundledFile(urlSchemeTask, requestURL: requestURL)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        lock.lock()
        let box = tileTasks.removeValue(
            forKey: ObjectIdentifier(urlSchemeTask as AnyObject))
        lock.unlock()
        // Bundled-file loads are synchronous and already finished;
        // only tile tasks need stopping/cancelling.
        box?.stop()
    }

    // MARK: Bundled files (synchronous, as Phase 1)

    private func serveBundledFile(_ urlSchemeTask: WKURLSchemeTask,
                                  requestURL: URL) {
        let fileName = requestURL.lastPathComponent
        let name = fileName.isEmpty ? "index.html" : fileName
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        guard let mime = Self.mimeTypes[name],
              let url = Bundle.main.url(forResource: base, withExtension: ext,
                                        subdirectory: "Map"),
              let data = try? Data(contentsOf: url) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = HTTPURLResponse(
            url: requestURL, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": mime,
                           "Content-Length": "\(data.count)",
                           "Cache-Control": "no-cache"])
            ?? URLResponse(url: requestURL, mimeType: mime,
                           expectedContentLength: data.count,
                           textEncodingName: "utf-8")
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    // MARK: Tiles (async via TileStore)

    private func startTileTask(_ urlSchemeTask: WKURLSchemeTask,
                               requestURL: URL, encodedPath: String) {
        // "/tiles/<percent-encoded original URL>": strip the prefix
        // and percent-decode exactly once, restoring the original
        // URL (including its own %-escapes, e.g. glyph fontstacks).
        let encoded = String(encodedPath.dropFirst("/tiles/".count))
        guard let decoded = encoded.removingPercentEncoding,
              let remoteURL = URL(string: decoded),
              TileStore.isAllowedRemoteURL(remoteURL) else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let box = TileTaskBox(task: urlSchemeTask)
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        lock.lock()
        tileTasks[key] = box
        lock.unlock()
        let task = Task { [weak self] in
            let result = await TileStore.shared.data(forRemoteURL: remoteURL)
            if let result {
                let response = HTTPURLResponse(
                    url: requestURL, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": result.contentType,
                        "Content-Length": "\(result.data.count)",
                        "Cache-Control": "no-cache",
                        // Same-origin by construction; harmless belt
                        // and braces if the page origin ever changes.
                        "Access-Control-Allow-Origin": "*",
                    ])
                    ?? URLResponse(url: requestURL,
                                   mimeType: result.contentType,
                                   expectedContentLength: result.data.count,
                                   textEncodingName: nil)
                box.deliver(response: response, data: result.data)
            } else {
                box.fail(URLError(.cannotLoadFromNetwork))
            }
            self?.forgetTileTask(box)
        }
        box.attach(task)
    }

    private func forgetTileTask(_ box: TileTaskBox) {
        lock.lock()
        let keys = tileTasks.filter { $0.value === box }.map(\.key)
        for key in keys {
            tileTasks.removeValue(forKey: key)
        }
        lock.unlock()
    }

    /// One in-flight tile scheme task. All state under `lock`;
    /// delivery holds the lock across the WKURLSchemeTask calls so
    /// stop() cannot interleave between the stopped check and the
    /// calls (didReceive after stop crashes in WebKit).
    private final class TileTaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private let task: WKURLSchemeTask
        private var fetchTask: Task<Void, Never>?
        private var stopped = false
        private var finished = false

        init(task: WKURLSchemeTask) {
            self.task = task
        }

        /// Record the fetch task; cancel it at once if stop already
        /// arrived before it was attached.
        func attach(_ fetchTask: Task<Void, Never>) {
            lock.lock()
            self.fetchTask = fetchTask
            let shouldCancel = stopped
            lock.unlock()
            if shouldCancel { fetchTask.cancel() }
        }

        func stop() {
            lock.lock()
            stopped = true
            let fetchTask = self.fetchTask
            lock.unlock()
            fetchTask?.cancel()
        }

        func deliver(response: URLResponse, data: Data) {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped, !finished else { return }
            finished = true
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        }

        func fail(_ error: Error) {
            lock.lock()
            defer { lock.unlock() }
            guard !stopped, !finished else { return }
            finished = true
            task.didFailWithError(error)
        }
    }
}
