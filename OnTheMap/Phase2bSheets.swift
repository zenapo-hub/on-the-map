import SwiftUI
import Combine
import CoreLocation
import UIKit

// Phase 2b sheets: place search (+ paste link/coordinates) and
// diagnostics/readiness. Every presentation here is attached to the
// view that triggers it (v0.2.1 lesson), never to the root view
// while a sheet is open. Colours use the dynamic Palette so both
// appearances stay readable.

/// Open-in buttons for a point: Google Maps / Waze / Street View.
/// Outbound links only; coordinates go to Google/Waze when tapped.
struct ExternalLinksRow: View {
    let coord: Coord
    var name: String?

    var body: some View {
        HStack(spacing: 8) {
            linkButton(title: "Google Maps", systemImage: "map",
                       url: MapLinks.googleMapsURL(coord: coord,
                                                   name: name))
            linkButton(title: "Waze", systemImage: "car",
                       url: MapLinks.wazeURL(coord: coord))
            linkButton(title: "Street View", systemImage: "camera",
                       url: MapLinks.streetViewURL(coord: coord))
        }
    }

    private func linkButton(title: String, systemImage: String,
                            url: URL?) -> some View {
        Button {
            if let url { UIApplication.shared.open(url) }
        } label: {
            Label(title, systemImage: systemImage)
                .font(.subheadline.bold())
                .foregroundStyle(Palette.onTint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Palette.tint,
                            in: RoundedRectangle(cornerRadius: 12))
        }
        .accessibilityLabel(title)
    }
}

// MARK: - Place search

struct SearchSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var searching = false
    @State private var errorMessage: String?
    @State private var searchedOnce = false
    @State private var searchTask: Task<Void, Never>?
    @State private var cache: [String: [SearchResult]] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Phase2Header(title: L10n.t("חיפוש מקום", "Search place"),
                             systemImage: "magnifyingglass")
                Divider().overlay(Palette.divider)
                HStack(spacing: 8) {
                    TextField(
                        L10n.t("שם מקום, נ״צ או קישור Waze/Google",
                               "Place name, coordinates or Waze/Google link"),
                        text: $query)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { runSearch(debounce: false) }
                        .onChange(of: query) { _, _ in
                            // Debounced 700 ms, never per keystroke
                            // (Nominatim usage policy).
                            runSearch(debounce: true)
                        }
                    if searching {
                        ProgressView()
                    }
                }
                Text(L10n.t(
                    "החיפוש נשלח ל־OpenStreetMap (Nominatim) עם אזור כללי בלבד, בלי מיקום מדויק. קישור מודבק נשלח ל־Google/Waze כדי לפענח אותו.",
                    "Search goes to OpenStreetMap (Nominatim) with a coarse area only, no precise location. A pasted link is sent to Google/Waze to resolve it."))
                    .font(.caption)
                    .foregroundStyle(Palette.secondary)
                if let errorMessage {
                    Text(errorMessage)
                        .font(.subheadline.bold())
                        .foregroundStyle(Palette.red)
                }
                if searchedOnce, results.isEmpty, !searching,
                   errorMessage == nil {
                    Text(L10n.t("לא נמצאו תוצאות",
                                "No results found"))
                        .foregroundStyle(Palette.secondary)
                }
                ForEach(results) { result in
                    resultRow(result)
                }
                if model.searchPin != nil {
                    Button(role: .destructive) {
                        model.clearSearchPin()
                    } label: {
                        Text(L10n.t("נקה סיכת חיפוש",
                                    "Clear search pin"))
                            .font(.body.bold())
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Palette.tint,
                                        in: RoundedRectangle(
                                            cornerRadius: 12))
                    }
                }
            }
            .padding(20)
        }
        .presentationDetents([.large])
    }

    private func resultRow(_ result: SearchResult) -> some View {
        HStack(spacing: 8) {
            Button {
                model.showSearchResult(result)
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: result.source == "local"
                          ? "mappin.circle" : "magnifyingglass.circle")
                        .foregroundStyle(Palette.onTint)
                        .frame(width: 40, height: 40)
                        .background(Palette.tint, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.name)
                            .font(.body.bold())
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Text(resultSubtitle(result))
                            .font(.caption)
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                model.addSearchResultAsRoutePoint(result)
                model.showSearchResult(result)
                dismiss()
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(Palette.green)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(L10n.addPoint)
        }
    }

    private func resultSubtitle(_ result: SearchResult) -> String {
        var parts: [String] = []
        if !result.region.isEmpty { parts.append(result.region) }
        if result.source == "local" {
            parts.append(L10n.t("מהשביל", "On this trail"))
        }
        if model.hasFix, let fix = model.fixCoord {
            parts.append(L10n.formatDistance(
                TrailMath.haversineM(fix, result.coord)))
        }
        return parts.joined(separator: " · ")
    }

    private func runSearch(debounce: Bool) {
        let text = query.trimmingCharacters(in: .whitespaces)
        searchTask?.cancel()
        guard text.count >= 2 else {
            results = []
            errorMessage = nil
            return
        }
        searchTask = Task { @MainActor in
            if debounce {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled else { return }
            }
            // Pasted link / coordinates resolve directly.
            let looksLikeLink = MapLinks.extractWazeURL(text) != nil
                || MapLinks.extractGoogleURL(text) != nil
                || MapLinks.parseCoordinates(text) != nil
            searching = true
            errorMessage = nil
            defer { searching = false }
            do {
                if looksLikeLink {
                    let resolved = try await MapLinks.resolve(text: text)
                    guard !Task.isCancelled else { return }
                    if let coord = resolved.coord {
                        results = [SearchResult(
                            name: resolved.name
                                ?? L10n.t("נקודה מקישור", "Point from link"),
                            region: "", lat: coord.lat, lon: coord.lon,
                            type: "", source: "link", score: 1)]
                    } else {
                        errorMessage = L10n.t(
                            "לא הצלחתי לפענח את הקישור",
                            "Could not resolve the link")
                        results = []
                    }
                } else if let cached = cache[text] {
                    results = cached
                } else {
                    let found = try await PlaceSearch.search(
                        query: text, bias: model.fixCoord,
                        local: model.places)
                    guard !Task.isCancelled else { return }
                    cache[text] = found
                    results = found
                }
                searchedOnce = true
            } catch {
                guard !Task.isCancelled else { return }
                searchedOnce = true
                results = []
                errorMessage = looksLikeLink
                    ? L10n.t("לא הצלחתי לפענח את הקישור — בדוק חיבור",
                             "Could not resolve the link — check connection")
                    : L10n.t("החיפוש נכשל — בדוק חיבור לאינטרנט",
                             "Search failed — check internet connection")
                DiagLog.log("search failed")
            }
        }
    }
}

// MARK: - Diagnostics / readiness

struct DiagnosticsSheet: View {
    @EnvironmentObject private var model: AppModel
    @State private var shareItem: ShareItem?
    @State private var voiceMessage: String?
    @State private var now = Date()
    private let timer = Timer.publish(every: 5, on: .main,
                                      in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Phase2Header(title: L10n.t("אבחון ומוכנות",
                                           "Diagnostics & readiness"),
                             systemImage: "stethoscope")
                Divider().overlay(Palette.divider)
                row(L10n.t("גרסה", "Version"),
                    ContentView.bundleVersion, ok: true)
                row(L10n.t("שביל פעיל", "Active trail"),
                    model.activeTrailName, ok: true)
                row(L10n.t("סוג פעילות", "Activity"),
                    model.activityProfile.label + " · "
                        + L10n.formatDistance(
                            Double(model.thresholdM)), ok: true)
                row(L10n.locationPermission, locationText,
                    ok: model.authorizationStatus == .authorizedAlways)
                row(L10n.t("מיקום מדויק", "Precise location"),
                    preciseText, ok: preciseOK)
                row(L10n.notificationsPermission,
                    model.notificationsAuthorized
                        ? L10n.permissionGranted : L10n.permissionMissing,
                    ok: model.notificationsAuthorized)
                row(L10n.t("ניטור", "Monitoring"),
                    model.monitoring ? L10n.on : L10n.off,
                    ok: model.monitoring)
                row(L10n.t("דיוק GPS אחרון", "Last GPS accuracy"),
                    model.lastRawAccuracyM > 0
                        ? L10n.formatDistance(model.lastRawAccuracyM)
                        : "—",
                    ok: model.lastRawAccuracyM > 0
                        && model.lastRawAccuracyM <= 50)
                row(L10n.t("גיל המיקום האחרון", "Last fix age"),
                    lastFixAgeText,
                    ok: lastFixAgeOK)
                row(L10n.deviation,
                    model.deviationM.isNaN
                        ? "—" : L10n.formatDistance(model.deviationM),
                    ok: !model.deviationM.isNaN
                        && model.deviationM <= Double(model.thresholdM))
                row(L10n.t("כיול", "Calibration"), calibrationText,
                    ok: model.calibration != nil)
                row(L10n.t("הנחיה קולית", "Voice guidance"),
                    voiceText,
                    ok: model.settings.voiceGuidance
                        && VoiceGuide.voiceInstalled(
                            language: model.voiceLanguage))
                row(L10n.t("סוללה", "Battery"), batteryText, ok: true)
                Text(L10n.t(
                    "לניטור עם מסך כבוי צריך מיקום ״תמיד״ ומדויק, התראות מאושרות, ולא לסגור את האפליקציה מהמחליף. מצב שקט/מיקוד עלול להשתיק צליל התראה.",
                    "For screen-off monitoring you need Always + precise location, notifications allowed, and not to swipe the app away. Silent/Focus may mute the alert sound."))
                    .font(.caption)
                    .foregroundStyle(Palette.secondary)
                HStack(spacing: 8) {
                    Button {
                        testVoice()
                    } label: {
                        Label(VoiceGuide.shared.speaking
                              ? L10n.t("עצור", "Stop")
                              : L10n.t("בדיקת קול", "Test voice"),
                              systemImage: "speaker.wave.2")
                            .font(.body.bold())
                            .foregroundStyle(Palette.onTint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(Palette.tint,
                                        in: RoundedRectangle(
                                            cornerRadius: 14))
                    }
                    Button {
                        shareLog()
                    } label: {
                        Label(L10n.t("שתף יומן", "Share log"),
                              systemImage: "square.and.arrow.up")
                            .font(.body.bold())
                            .foregroundStyle(Palette.onTint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(Palette.tint,
                                        in: RoundedRectangle(
                                            cornerRadius: 14))
                    }
                }
                if let voiceMessage {
                    Text(voiceMessage)
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondary)
                }
                Divider().overlay(Palette.divider)
                Text(L10n.t("יומן אחרון", "Recent log"))
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                Text(DiagLog.tail(lines: 30).isEmpty
                     ? L10n.t("היומן ריק", "Log is empty")
                     : DiagLog.tail(lines: 30))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Palette.secondary)
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(20)
        }
        .presentationDetents([.large])
        .onReceive(timer) { now = $0 }
        .sheet(item: $shareItem) { item in
            ShareSheet(url: item.url)
        }
    }

    private func row(_ title: String, _ value: String,
                     ok: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill"
                                  : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? Palette.green : Palette.orange)
            Text(title)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var locationText: String {
        switch model.authorizationStatus {
        case .authorizedAlways: return L10n.alwaysLocation
        case .authorizedWhenInUse: return L10n.whileUsingLocation
        case .denied, .restricted: return L10n.locationDenied
        default: return L10n.permissionMissing
        }
    }

    private var preciseOK: Bool {
        CLLocationManager().accuracyAuthorization == .fullAccuracy
    }

    private var preciseText: String {
        preciseOK ? L10n.on : L10n.t("מופחת", "Reduced")
    }

    private var lastFixAgeText: String {
        guard let last = model.lastAcceptedFixAt else { return "—" }
        let age = Int(now.timeIntervalSince(last))
        return L10n.isolate("\(max(0, age))") + " "
            + L10n.t("שנ׳", "s")
    }

    private var lastFixAgeOK: Bool {
        guard let last = model.lastAcceptedFixAt else { return false }
        return now.timeIntervalSince(last) <= 45
    }

    private var calibrationText: String {
        guard let calibration = model.calibration else {
            return L10n.none
        }
        return L10n.formatDistance(calibration.offsetM) + " · "
            + L10n.t("משקל", "weight") + " "
            + L10n.isolate(String(
                format: "%.0f%%", model.calibrationWeight * 100))
    }

    private var voiceText: String {
        let language = model.voiceLanguage == "he"
            ? L10n.t("עברית", "Hebrew") : L10n.t("אנגלית", "English")
        let installed = VoiceGuide.voiceInstalled(
            language: model.voiceLanguage)
        return (model.settings.voiceGuidance ? L10n.on : L10n.off)
            + " · " + language
            + (installed ? "" : " · "
               + L10n.t("אין קול מותקן", "no voice installed"))
    }

    private var batteryText: String {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        if level < 0 { return "—" }
        let percent = Int((level * 100).rounded())
        let charging = UIDevice.current.batteryState == .charging
            || UIDevice.current.batteryState == .full
        return L10n.isolate("\(percent)%")
            + (charging ? " · " + L10n.t("נטען", "charging") : "")
    }

    private func testVoice() {
        if VoiceGuide.shared.speaking {
            VoiceGuide.shared.stop()
            return
        }
        let hebrew = model.voiceLanguage == "he"
        let ok = VoiceGuide.shared.speak(
            VoiceGuide.testScript(hebrew: hebrew),
            language: model.voiceLanguage)
        voiceMessage = ok ? nil : L10n.t(
            "אין קול מותקן לשפה שנבחרה — הורד קול בהגדרות iOS ← נגישות ← תוכן מדובר",
            "No voice installed for the chosen language — download one in iOS Settings → Accessibility → Spoken Content")
    }

    private func shareLog() {
        let text = DiagLog.readAll()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("on-the-map-diag.log")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            shareItem = ShareItem(url: url)
        } catch {
            voiceMessage = L10n.t("שיתוף היומן נכשל",
                                  "Sharing the log failed")
        }
    }
}
