import SwiftUI
import WebKit

/// Bundled MapLibre GL JS map (same page/assets as Android) in a
/// WKWebView. The bundled Map folder is served through a custom
/// appmap:// URL scheme handler (not file://), so the page has a real
/// origin and MapLibre can fetch style.json, start its worker and load
/// https tiles/glyphs like a normal web page. Native -> JS uses the
/// page's window.* API; JS -> native goes through the
/// window.AndroidMap shim injected into index.html, which posts to the
/// "iosMap" script message handler.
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
        configuration.applicationNameForUserAgent = "AlHamapaApp/0.1.0"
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
        // MapSchemeHandler. Remote tiles/glyphs are https (no ATS
        // exception needed).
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
        private var lastRecenterCounter = 0
        private var lastFitCounter = 0
        private var lastResetNorthCounter = 0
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

            if lastTrailId != model.trail.id {
                lastTrailId = model.trail.id
                lastPinsSignature = nil
                lastDirectionSignature = nil
                evaluate("window.setTrail(\(Self.quoted(model.geometry.geoJSONString())))")
                evaluate("window.setTrailColor(\"#ef6c00\")")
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
                .joined(separator: "|") + "#" + model.trail.id
            if lastPinsSignature != pinsSignature {
                lastPinsSignature = pinsSignature
                evaluate("window.setRoutePoints(\(Self.quoted(routePinsJSON())))")
            }

            // Route direction arrows (computed segment path)
            let directionSignature = model.computedRoute
                .map { "\(model.trail.id):\($0.totalM):\($0.points.count)" } ?? "none"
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
                default:
                    // onRoutePointTap / onPlaceTap / onKeyPointTap /
                    // onMapCenter: no Phase 1 action.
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

/// Serves the bundled Map folder over appmap://map/<file>. Only the
/// known map files are served; anything else fails. This gives the
/// page a real origin (unlike file://), which MapLibre needs to fetch
/// style.json and run its worker in WKWebView.
final class MapSchemeHandler: NSObject, WKURLSchemeHandler {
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

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let fileName = urlSchemeTask.request.url?.lastPathComponent ?? ""
        let name = fileName.isEmpty ? "index.html" : fileName
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        guard let mime = Self.mimeTypes[name],
              let url = Bundle.main.url(forResource: base, withExtension: ext,
                                        subdirectory: "Map"),
              let data = try? Data(contentsOf: url),
              let requestURL = urlSchemeTask.request.url else {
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

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // Loads are synchronous and tiny; nothing to cancel.
    }
}
