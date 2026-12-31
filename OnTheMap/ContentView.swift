import SwiftUI
import CoreLocation
import UIKit
import UniformTypeIdentifiers

enum SheetKind: Identifiable {
    case menu, trails, layers, routePoints, settings, about
    case offline, recordings, places, keyPoints
    case search, diagnostics
    var id: Int { hashValue }
}

enum Palette {
    static let green = Color(red: 0.180, green: 0.490, blue: 0.196)      // #2E7D32
    static let orange = Color(red: 0.937, green: 0.424, blue: 0.000)     // #EF6C00
    static let red = Color(red: 0.780, green: 0.157, blue: 0.157)        // #C62828
    static let dark = Color(red: 0.106, green: 0.263, blue: 0.153)       // #1B4332
    // Sheet colours follow the system appearance: fixed dark-green
    // text on the black dark-mode sheet was nearly unreadable
    // (v0.2.0 device screenshot). `onLight` stays fixed for the
    // always-white map controls; `onTint` is the foreground that
    // sits on `tint` backgrounds in either appearance.
    static let text = dynamic(light: Color(red: 0.078, green: 0.149, blue: 0.110),
                              dark: Color(red: 0.910, green: 0.949, blue: 0.918))
    static let onLight = Color(red: 0.078, green: 0.149, blue: 0.110)    // #14261C
    static let secondary = dynamic(light: Color(red: 0.373, green: 0.447, blue: 0.404),
                                   dark: Color(red: 0.663, green: 0.741, blue: 0.690))
    static let divider = dynamic(light: Color(red: 0.886, green: 0.918, blue: 0.890),
                                 dark: Color(red: 0.200, green: 0.275, blue: 0.227))
    static let tint = dynamic(light: Color(red: 0.910, green: 0.937, blue: 0.914),
                              dark: Color(red: 0.133, green: 0.220, blue: 0.169))
    static let onTint = dynamic(light: Color(red: 0.106, green: 0.263, blue: 0.153),
                                dark: Color(red: 0.647, green: 0.839, blue: 0.655))

    private static func dynamic(light: Color, dark: Color) -> Color {
        Color(UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }
    static let cardDark = Color(red: 0.071, green: 0.149, blue: 0.106)   // #12261B
    static let onTrail = Color(red: 0.506, green: 0.780, blue: 0.518)    // #81C784
    static let warning = Color(red: 1.000, green: 0.714, blue: 0.302)    // #FFB74D
    static let offTrail = Color(red: 1.000, green: 0.541, blue: 0.502)   // #FF8A80
    static let idle = Color(red: 0.616, green: 0.710, blue: 0.655)       // #9DB8A6
    static let blue = Color(red: 0.082, green: 0.396, blue: 0.753)       // #1565C0
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var sheet: SheetKind?

    var body: some View {
        ZStack {
            TrailMapView(model: model)
                .ignoresSafeArea()
                // Detail sheet for map taps, hosted on the map view
                // itself. Presentations must not pile up on the root
                // view: in v0.2.0 the file importer, import alert,
                // share sheet, detail sheets and permission sheet
                // all hung off ContentView next to the main sheet,
                // and SwiftUI presented none of them from inside an
                // already-open sheet ("Add from GPX file" did
                // nothing). Each presentation now lives on the view
                // that triggers it.
                .sheet(item: mapDetail) { detail in
                    Group {
                        switch detail {
                        case .place(let place):
                            PlaceDetailSheet(place: place)
                        case .keyPoint(let point):
                            KeyPointDetailSheet(point: point)
                        }
                    }
                    .environment(\.layoutDirection,
                                 L10n.isHebrew ? .rightToLeft : .leftToRight)
                }

            VStack(spacing: 8) {
                topBar
                if model.pickingPoint {
                    pickingBanner
                } else if let banner = model.bannerMessage {
                    Text(banner)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Palette.dark.opacity(0.92), in: Capsule())
                        .padding(.horizontal, 16)
                }
                Spacer()
                if model.monitoring && model.hasFix
                    && model.status == .deviated {
                    directionCard
                }
                if let turn = model.nextTurn, model.monitoring,
                   model.snapshot.progressKnown,
                   turn.progressM - model.snapshot.doneM
                       <= TurnEngine.showDistanceM,
                   turn.progressM - model.snapshot.doneM > -10 {
                    turnBanner(turn)
                }
                if model.alerting {
                    mutePill
                }
                HStack(alignment: .bottom) {
                    Spacer()
                    sideControls
                }
                bottomCard
                    .sheet(isPresented: $model.showPermissionExplanation) {
                        permissionExplanation
                            .environment(\.layoutDirection,
                                         L10n.isHebrew ? .rightToLeft
                                             : .leftToRight)
                            .interactiveDismissDisabled(true)
                    }
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .environment(\.layoutDirection,
                     L10n.isHebrew ? .rightToLeft : .leftToRight)
        .sheet(item: $sheet) { kind in
            sheetContent(kind)
                .environment(\.layoutDirection,
                             L10n.isHebrew ? .rightToLeft : .leftToRight)
        }
        .onOpenURL { url in
            guard url.pathExtension.lowercased() == "gpx" else { return }
            openLibraryAndStageImport(url)
        }
    }

    /// GPX opened from Files/Mail: the import name prompt lives in
    /// the library sheet, so bring that sheet up first, then stage.
    private func openLibraryAndStageImport(_ url: URL) {
        if sheet == .trails {
            model.stageGpxImport(url: url)
            return
        }
        sheet = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            sheet = .trails
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                model.stageGpxImport(url: url)
            }
        }
    }

    private enum MapDetail: Identifiable {
        case place(TrailPlace)
        case keyPoint(KeyPoint)
        var id: String {
            switch self {
            case .place(let place): return "place-" + place.id
            case .keyPoint(let point): return "keypoint-" + point.id
            }
        }
    }

    private var mapDetail: Binding<MapDetail?> {
        Binding(
            get: {
                if let place = model.selectedPlace {
                    return .place(place)
                }
                if let point = model.selectedKeyPoint {
                    return .keyPoint(point)
                }
                return nil
            },
            set: { newValue in
                if newValue == nil {
                    model.selectedPlace = nil
                    model.selectedKeyPoint = nil
                }
            })
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            roundButton(systemImage: "ellipsis", label: L10n.menu) {
                sheet = .menu
            }
            Button {
                sheet = .trails
            } label: {
                Text(model.activeTrailName)
                    .font(.headline)
                    .foregroundStyle(Palette.onLight)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(.white, in: Capsule())
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            }
            .accessibilityLabel(L10n.trailLibrary)
            Spacer()
            roundButton(systemImage: "square.3.layers.3d",
                        label: L10n.mapLayers) {
                sheet = .layers
            }
        }
    }

    private func roundButton(systemImage: String, label: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.onLight)
                .frame(width: 40, height: 40)
                .background(.white, in: Circle())
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
        }
        .accessibilityLabel(label)
    }

    private var pickingBanner: some View {
        Button {
            model.pickingPoint = false
        } label: {
            Text(L10n.tapMapToChoosePoint + " · " + L10n.cancel)
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Palette.red, in: Capsule())
        }
    }

    private var sideControls: some View {
        VStack(spacing: 8) {
            if abs(TrailMath.relativeBearingDeg(
                bearing: model.mapBearing, heading: 0)) > 1 {
                roundButton(systemImage: "location.north.line",
                            label: L10n.backToNorth) {
                    model.requestResetNorth()
                }
            }
            roundButton(systemImage: model.settings.headingUp
                            ? "location.north.fill" : "location.north",
                        label: L10n.t("כיוון מפה", "Map orientation")) {
                model.setHeadingUp(!model.settings.headingUp)
            }
            Button {
                model.requestRecenter()
            } label: {
                Image(systemName: "location.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(model.follow ? Palette.blue : Palette.onLight)
                    .frame(width: 40, height: 40)
                    .background(model.follow
                                ? Color(red: 1.0, green: 0.878, blue: 0.714)
                                : .white,
                                in: Circle())
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            }
            .accessibilityLabel(L10n.centreOnMap)
        }
    }

    // MARK: Direction card + mute

    private var directionCard: some View {
        HStack(spacing: 14) {
            // Arrow only with a real compass heading (Android shows it
            // only while deviated with reliable compass).
            if let heading = model.headingDeg {
                BackToTrailArrow(
                    relativeBearing: TrailMath.relativeBearingDeg(
                        bearing: model.bearingToTrail, heading: heading),
                    heading: heading, color: Palette.red)
                    .frame(width: 56, height: 56)
            }
            Text(L10n.directionToTrailText(distanceM: model.deviationM,
                                           bearing: model.bearingToTrail))
                .font(.headline)
                .foregroundStyle(Palette.onLight)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.white.opacity(0.95),
                    in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
    }

    private func turnBanner(_ turn: TrailTurn) -> some View {
        let distance = max(0, turn.progressM - model.snapshot.doneM)
        return HStack(spacing: 10) {
            Image(systemName: turn.direction > 0
                  ? "arrow.turn.up.right" : "arrow.turn.up.left")
                .font(.title3.bold())
            Text((turn.isFork
                  ? L10n.t("מזלג — בחר את הענף ", "Fork — take the ")
                      + (turn.direction > 0
                         ? L10n.t("הימני", "right branch")
                         : L10n.t("השמאלי", "left branch"))
                  : L10n.t("פנה ", "Turn ")
                      + (turn.direction > 0
                         ? L10n.t("ימינה", "right")
                         : L10n.t("שמאלה", "left")))
                 + " · " + L10n.formatDistance(distance))
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Palette.onLight)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.white.opacity(0.95),
                    in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
    }

    private var mutePill: some View {
        Button {
            model.toggleMute()
        } label: {
            Label(model.muted ? L10n.remindersMuted : L10n.muteReminders,
                  systemImage: model.muted ? "bell.slash.fill" : "bell.slash")
                .font(.subheadline.bold())
                .foregroundStyle(Palette.orange)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color(red: 1.0, green: 0.953, blue: 0.878),
                            in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
        }
    }

    // MARK: Bottom status card

    private var deviationColor: Color {
        if !model.monitoring { return Palette.idle }
        if !model.hasFix || model.gpsSearching { return Palette.warning }
        switch model.status {
        case .onTrail: return Palette.onTrail
        case .approaching: return Palette.warning
        case .deviated: return Palette.offTrail
        }
    }

    private var deviationText: String {
        if !model.monitoring {
            return L10n.deviation + " —"
        }
        if !model.hasFix || model.gpsSearching {
            return L10n.searchingLocation
        }
        var text = L10n.deviation + " " + L10n.formatDistance(model.deviationM)
        if model.gpsDegraded {
            text += " · " + L10n.t("מופחת", "reduced")
        }
        return text
    }

    private var centreText: String {
        let snap = model.snapshot
        if model.computedRoute == nil {
            return model.routePoints.isEmpty
                ? L10n.addStartAndFinish : L10n.finishMissing
        }
        if snap.farFromRoute {
            return L10n.farFromRoute
        }
        if !model.monitoring || !snap.progressKnown {
            return L10n.total + " " + L10n.formatKm(snap.totalM)
        }
        return L10n.toFinish + " " + L10n.formatKm(snap.remainM)
    }

    private var etaText: String {
        let snap = model.snapshot
        guard model.computedRoute != nil, let eta = snap.etaDate else {
            return L10n.arrival + " —"
        }
        let prefix = snap.etaIsEstimate ? L10n.estimatedArrival : L10n.arrival
        return prefix + " " + L10n.formatClock(eta)
    }

    private var percentText: String {
        let snap = model.snapshot
        guard model.computedRoute != nil else { return "" }
        if snap.farFromRoute {
            return L10n.formatKm(snap.totalM)
        }
        let percent = Int(snap.percent.rounded())
        return L10n.isolate("\(percent)%") + " · "
            + L10n.isolate(String(format: "%.1f / %.1f",
                                  snap.doneM / 1000, snap.totalM / 1000))
            + " " + L10n.kmShort
    }

    private var startName: String {
        guard let first = model.routePoints.first else {
            return model.activeTrailName
        }
        return L10n.pointDisplayName(first, index: 0,
                                     count: model.routePoints.count)
    }

    private var endName: String {
        guard model.routePoints.count > 1,
              let last = model.routePoints.last else { return "" }
        return L10n.pointDisplayName(last, index: model.routePoints.count - 1,
                                     count: model.routePoints.count)
    }

    private var bottomCard: some View {
        VStack(spacing: 7) {
            Button {
                sheet = .routePoints
            } label: {
                VStack(spacing: 5) {
                    HStack(spacing: 6) {
                        Text(deviationText)
                            .foregroundStyle(deviationColor)
                            .frame(maxWidth: .infinity,
                                   alignment: .leading)
                        Text(centreText)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                        Text(etaText)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity,
                                   alignment: .trailing)
                    }
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                    HStack(spacing: 6) {
                        Text(startName)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(percentText)
                            .foregroundStyle(Palette.warning)
                            .frame(maxWidth: .infinity)
                        Text(endName)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                    progressBar
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.routePoints)

            HStack(spacing: 8) {
                Button {
                    if model.monitoring {
                        model.stopMonitoring()
                    } else {
                        model.startMonitoringTapped()
                    }
                } label: {
                    Label(model.monitoring ? L10n.stopMonitoring
                                           : L10n.startMonitoring,
                          systemImage: model.monitoring ? "stop.fill"
                                                        : "play.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(model.monitoring ? Palette.red
                                                     : Palette.green,
                                    in: RoundedRectangle(cornerRadius: 16))
                }
                if model.monitoring {
                    Button {
                        model.toggleMute()
                    } label: {
                        Image(systemName: model.muted ? "bell.slash.fill"
                                                      : "bell.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(Palette.orange,
                                        in: RoundedRectangle(cornerRadius: 16))
                    }
                    .accessibilityLabel(L10n.muteReminders)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(Palette.cardDark.opacity(0.88),
                    in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
    }

    private var progressBar: some View {
        GeometryReader { geo in
            let fraction = model.snapshot.totalM > 0
                ? min(1, max(0, model.snapshot.doneM / model.snapshot.totalM))
                : 0
            ZStack(alignment: L10n.isHebrew ? .trailing : .leading) {
                Capsule()
                    .fill(.white.opacity(0.85))
                Capsule()
                    .fill(Palette.orange)
                    .frame(width: geo.size.width * fraction)
                if let route = model.computedRoute, route.totalM > 0 {
                    ForEach(Array(route.pointProgressM.enumerated()),
                            id: \.offset) { index, progress in
                        if index > 0 && index < route.points.count - 1 {
                            Circle()
                                .fill(progress <= model.snapshot.doneM
                                      ? Color(red: 0.392, green: 0.710,
                                              blue: 0.965)
                                      : Palette.blue)
                                .frame(width: 9, height: 9)
                                .position(
                                    x: L10n.isHebrew
                                        ? geo.size.width
                                            * (1 - progress / route.totalM)
                                        : geo.size.width
                                            * (progress / route.totalM),
                                    y: geo.size.height / 2)
                        }
                    }
                }
            }
        }
        .frame(height: 10)
    }

    // MARK: Sheets

    @ViewBuilder
    private func sheetContent(_ kind: SheetKind) -> some View {
        switch kind {
        case .menu: menuSheet
        case .trails: trailsSheet
        case .layers: layersSheet
        case .routePoints: routePointsSheet
        case .settings: settingsSheet
        case .about: aboutSheet
        case .offline: OfflineSheet()
        case .recordings: RecordingsSheet()
        case .places: PlacesSheet()
        case .keyPoints: KeyPointsSheet()
        case .search: SearchSheet()
        case .diagnostics: DiagnosticsSheet()
        }
    }

    private func sheetHeader(_ title: String, systemImage: String,
                             onClose: (() -> Void)? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.onTint)
                .frame(width: 42, height: 42)
                .background(Palette.tint, in: Circle())
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer()
            Button {
                if let onClose { onClose() } else { sheet = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 40, height: 40)
                    .background(Palette.tint,
                                in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel(L10n.close)
        }
    }

    private func menuRow(title: String, subtitle: String,
                         systemImage: String,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.onTint)
                    .frame(width: 46, height: 46)
                    .background(Palette.tint, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.bold())
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Image(systemName: L10n.isHebrew ? "chevron.left"
                                                : "chevron.right")
                    .foregroundStyle(Palette.secondary)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var menuSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                sheetHeader(L10n.menu, systemImage: "ellipsis.circle")
                Divider().overlay(Palette.divider)
                menuRow(title: L10n.routePoints,
                        subtitle: routeSummary,
                        systemImage: "mappin.and.ellipse") {
                    sheet = .routePoints
                }
                menuRow(title: L10n.trailLibrary,
                        subtitle: model.activeTrailName,
                        systemImage: "map") {
                    sheet = .trails
                }
                menuRow(title: L10n.mapLayers,
                        subtitle: baseModeName(model.settings.baseMode),
                        systemImage: "square.3.layers.3d") {
                    sheet = .layers
                }
                menuRow(title: L10n.t("מקומות ושירותים", "Places and services"),
                        subtitle: L10n.t("מקומות עם שמות לאורך המסלול",
                                         "Named places along the route"),
                        systemImage: "mappin.circle") {
                    sheet = .places
                }
                menuRow(title: L10n.t("נקודות מפתח", "Key points"),
                        subtitle: L10n.t("הסברים ושאלות לאורך המסלול",
                                         "Explanations and questions on the route"),
                        systemImage: "star.circle") {
                    sheet = .keyPoints
                }
                menuRow(title: L10n.t("הקלטות", "Recordings"),
                        subtitle: L10n.t("המסלול בפועל, עם ייצוא GPX",
                                         "Actual track, with GPX export"),
                        systemImage: "record.circle") {
                    sheet = .recordings
                }
                menuRow(title: L10n.t("מפות לא מקוונות", "Offline maps"),
                        subtitle: L10n.t("הורדת מפה למסלול בלי רשת",
                                         "Download the route map for offline use"),
                        systemImage: "arrow.down.circle") {
                    sheet = .offline
                }
                menuRow(title: L10n.t("חיפוש מקום", "Search place"),
                        subtitle: L10n.t("שם מקום, נ״צ או קישור Waze/Google",
                                         "Place name, coordinates or Waze/Google link"),
                        systemImage: "magnifyingglass") {
                    sheet = .search
                }
                menuRow(title: L10n.t("אבחון ומוכנות",
                                      "Diagnostics & readiness"),
                        subtitle: L10n.t("מיקום, הרשאות, קול, יומן",
                                         "Location, permissions, voice, log"),
                        systemImage: "stethoscope") {
                    sheet = .diagnostics
                }
                menuRow(title: L10n.settings,
                        subtitle: L10n.deviationThreshold + " · "
                            + L10n.alertSound,
                        systemImage: "gearshape") {
                    sheet = .settings
                }
                menuRow(title: L10n.about,
                        subtitle: L10n.version + " " + Self.bundleVersion,
                        systemImage: "info.circle") {
                    sheet = .about
                }
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
    }

    private var routeSummary: String {
        if model.computedRoute == nil {
            return model.routePoints.isEmpty
                ? L10n.addStartAndFinish : L10n.finishMissing
        }
        return L10n.total + " " + L10n.formatKm(model.snapshot.totalM)
    }

    private func baseModeName(_ mode: MapBaseMode) -> String {
        switch mode {
        case .regular: return L10n.regular
        case .topo: return L10n.topographic
        case .satellite: return L10n.aerialPhoto
        }
    }

    private var trailsSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                sheetHeader(L10n.trailLibrary, systemImage: "map")
                Divider().overlay(Palette.divider)
                ForEach(BuiltinTrail.all) { trail in
                    Button {
                        // Close first so the "stop monitoring first"
                        // banner is visible when monitoring blocks it.
                        sheet = nil
                        model.selectTrail(trail)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "figure.hiking")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Palette.orange)
                                .frame(width: 46, height: 46)
                                .background(Palette.tint, in: Circle())
                                .overlay(Circle().stroke(
                                    Palette.orange, lineWidth: 2))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(trail.name(hebrew: L10n.isHebrew)
                                     + (trail.id == model.activeTrailId ? " ✓" : ""))
                                    .font(.body.bold())
                                    .foregroundStyle(Palette.text)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Text(L10n.builtIn + " · "
                                     + L10n.isolate(String(
                                        format: "%.1f", trail.approxLengthKm))
                                     + " " + L10n.kmShort
                                     + (trail.id == model.activeTrailId
                                        ? " · " + L10n.activeNow : ""))
                                    .font(.subheadline)
                                    .foregroundStyle(Palette.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: L10n.isHebrew
                                    ? "chevron.left" : "chevron.right")
                                .foregroundStyle(Palette.secondary)
                        }
                        .padding(8)
                        .background(trail.id == model.activeTrailId
                                    ? Palette.tint : .clear,
                                    in: RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                LibraryTrailsSection()
            }
            .padding(20)
        }
        .presentationDetents([.large])
    }

    private var layersSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                sheetHeader(L10n.mapLayers,
                            systemImage: "square.3.layers.3d")
                Divider().overlay(Palette.divider)
                layerRow(mode: .regular, title: L10n.regular,
                         subtitle: L10n.regularMapSubtitle,
                         systemImage: "map")
                layerRow(mode: .topo, title: L10n.topographic,
                         subtitle: L10n.topoSubtitle,
                         systemImage: "mountain.2")
                layerRow(mode: .satellite, title: L10n.aerialPhoto,
                         subtitle: L10n.aerialSubtitle,
                         systemImage: "globe.europe.africa")
            }
            .padding(20)
        }
        .presentationDetents([.medium])
    }

    private func layerRow(mode: MapBaseMode, title: String,
                          subtitle: String, systemImage: String) -> some View {
        Button {
            model.setBaseMode(mode)
            sheet = nil
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.onTint)
                    .frame(width: 46, height: 46)
                    .background(Palette.tint, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.bold())
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                if model.settings.baseMode == mode {
                    Text("✓")
                        .font(.body.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Palette.green, in: Capsule())
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var routePointsSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                sheetHeader(L10n.routePoints,
                            systemImage: "mappin.and.ellipse")
                Divider().overlay(Palette.divider)
                Text(routeSummary
                     + (model.snapshot.paceReady && model.snapshot.paceKmh != nil
                        ? " · " + L10n.pace + " "
                            + L10n.isolate(String(
                                format: "%.1f", model.snapshot.paceKmh ?? 0))
                            + " " + L10n.kmhShort
                        : ""))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
                if model.routePoints.isEmpty {
                    Text(L10n.addStartAndFinish)
                        .font(.body)
                        .foregroundStyle(Palette.secondary)
                        .padding(.vertical, 8)
                }
                ForEach(Array(model.routePoints.enumerated()),
                        id: \.element.id) { index, point in
                    HStack(spacing: 12) {
                        Text(L10n.roleLabel(index: index,
                                            count: model.routePoints.count))
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(width: 74, height: 30)
                            .background(index == 0 ? Palette.green
                                        : (index == model.routePoints.count - 1
                                           && model.routePoints.count > 1
                                           ? Palette.dark : Palette.blue),
                                        in: Capsule())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pointDisplayName(
                                point, index: index,
                                count: model.routePoints.count))
                                .font(.body.bold())
                                .foregroundStyle(Palette.text)
                                .lineLimit(1)
                            if let route = model.computedRoute,
                               index < route.pointProgressM.count {
                                Text(L10n.fromStart + " "
                                     + L10n.formatKm(route.pointProgressM[index]))
                                    .font(.subheadline)
                                    .foregroundStyle(Palette.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        Button(role: .destructive) {
                            model.deleteRoutePoint(id: point.id)
                        } label: {
                            Image(systemName: "trash")
                                .frame(width: 40, height: 40)
                        }
                        .accessibilityLabel(L10n.deletePoint)
                    }
                    .padding(.vertical, 4)
                }
                ElevationSection()
                Button {
                    sheet = nil
                    model.pickingPoint = true
                } label: {
                    Label(L10n.addPoint, systemImage: "plus")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(Palette.green,
                                    in: RoundedRectangle(cornerRadius: 16))
                }
                HStack(spacing: 8) {
                    Button {
                        model.resetPace()
                    } label: {
                        Text(L10n.resetPace)
                            .font(.body.bold())
                            .foregroundStyle(Palette.onTint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(Palette.tint,
                                        in: RoundedRectangle(cornerRadius: 14))
                    }
                    Button(role: .destructive) {
                        model.clearRoutePoints()
                    } label: {
                        Text(L10n.clearAllPoints)
                            .font(.body.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(Palette.tint,
                                        in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
    }

    private var settingsSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                sheetHeader(L10n.settings, systemImage: "gearshape")
                Divider().overlay(Palette.divider)

                Text(L10n.deviationThreshold)
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                Text(model.activeTrailName + " · "
                     + L10n.alertAbove + " "
                     + L10n.formatDistance(Double(model.thresholdM)))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
                HStack(spacing: 8) {
                    ForEach([25, 50, 75, 100, 150], id: \.self) { value in
                        Button {
                            model.setThreshold(value)
                        } label: {
                            Text(L10n.isolate("\(value)"))
                                .font(.body.bold())
                                .foregroundStyle(model.thresholdM == value
                                                 ? .white : Palette.text)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(model.thresholdM == value
                                            ? Palette.green : Palette.tint,
                                            in: Capsule())
                        }
                        .accessibilityLabel(
                            L10n.formatDistance(Double(value)))
                    }
                }
                Text(L10n.defaultThreshold + ": "
                     + L10n.formatDistance(
                        Double(model.activityProfile.defaultThresholdM))
                     + (model.thresholdIsManual
                        ? " · " + L10n.t("נבחר ידנית", "picked by hand")
                        : ""))
                    .font(.caption)
                    .foregroundStyle(Palette.secondary)
                if model.thresholdIsManual {
                    Button {
                        model.resetThresholdToActivityDefault()
                    } label: {
                        Text(L10n.t("חזור לסף ברירת המחדל",
                                    "Back to default threshold"))
                            .font(.subheadline.bold())
                            .foregroundStyle(Palette.onTint)
                    }
                }

                Divider().overlay(Palette.divider)
                Text(L10n.t("סוג פעילות", "Activity"))
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                HStack(spacing: 8) {
                    ForEach(ActivityProfile.all) { profile in
                        Button {
                            model.setActivityProfile(profile)
                        } label: {
                            Text(profile.label)
                                .font(.body.bold())
                                .foregroundStyle(
                                    model.activityProfile.id == profile.id
                                        ? .white : Palette.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(
                                    model.activityProfile.id == profile.id
                                        ? Palette.green : Palette.tint,
                                    in: Capsule())
                        }
                    }
                }
                Text(L10n.t(
                    "קובע סף ברירת מחדל וקצב צפוי לחישוב הגעה. סף שנבחר ידנית נשמר.",
                    "Sets the default threshold and expected pace for arrival. A hand-picked threshold is kept."))
                    .font(.caption)
                    .foregroundStyle(Palette.secondary)

                Divider().overlay(Palette.divider)
                Text(L10n.iAmOnTheTrail)
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                if let calibration = model.calibration {
                    Text(L10n.t("כיול פעיל", "Calibration active")
                         + " · " + L10n.formatDistance(calibration.offsetM)
                         + " · " + L10n.t("דועך עם מרחק וזמן",
                                          "fades with distance and time"))
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondary)
                    Button(role: .destructive) {
                        model.clearCalibration()
                    } label: {
                        Text(L10n.t("בטל כיול", "Clear calibration"))
                            .font(.body.bold())
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Palette.tint,
                                        in: RoundedRectangle(
                                            cornerRadius: 12))
                    }
                } else {
                    Button {
                        model.calibrateNow()
                    } label: {
                        Text(L10n.iAmOnTheTrail)
                            .font(.body.bold())
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(Palette.green,
                                        in: RoundedRectangle(
                                            cornerRadius: 14))
                    }
                    Text(L10n.t(
                        "עמוד על השביל המסומן והקש. מתקן היסט מקומי של קו המפה, עד 75 מטר.",
                        "Stand on the blazed trail and tap. Corrects a local map-line offset, up to 75 m."))
                        .font(.caption)
                        .foregroundStyle(Palette.secondary)
                }

                Divider().overlay(Palette.divider)
                Text(L10n.alertSettings)
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                Toggle(L10n.alertSound, isOn: Binding(
                    get: { model.settings.soundOn },
                    set: { model.setSoundOn($0) }))
                Toggle(L10n.vibration, isOn: Binding(
                    get: { model.settings.vibrateOn },
                    set: { model.setVibrateOn($0) }))
                Toggle(L10n.t("הצג מקומות על המפה", "Show places on map"),
                       isOn: Binding(
                           get: { model.settings.showPlaces },
                           set: { model.setShowPlaces($0) }))
                Toggle(L10n.t("הצג נקודות מפתח על המפה",
                              "Show key points on map"),
                       isOn: Binding(
                           get: { model.settings.showKeyPoints },
                           set: { model.setShowKeyPoints($0) }))
                Toggle(L10n.t("הקלט מסלול בזמן ניטור",
                              "Record track while monitoring"),
                       isOn: Binding(
                           get: { model.settings.recordTrack },
                           set: { model.setRecordTrack($0) }))
                Toggle(L10n.t("רטט בפניות", "Vibrate at turns"),
                       isOn: Binding(
                           get: { model.settings.turnVibrate },
                           set: { model.setTurnVibrate($0) }))
                Toggle(L10n.t("הנחיה קולית", "Voice guidance"),
                       isOn: Binding(
                           get: { model.settings.voiceGuidance },
                           set: { model.setVoiceGuidance($0) }))
                if model.settings.voiceGuidance {
                    HStack {
                        Text(L10n.t("שפת קול", "Voice language"))
                        Spacer()
                        Picker(L10n.t("שפת קול", "Voice language"),
                               selection: Binding(
                                   get: { model.voiceLanguage },
                                   set: { model.setVoiceLanguage($0) })) {
                            Text(L10n.t("עברית", "Hebrew")).tag("he")
                            Text(L10n.t("אנגלית", "English")).tag("en")
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 180)
                    }
                    if !VoiceGuide.voiceInstalled(
                        language: model.voiceLanguage) {
                        Text(L10n.t(
                            "אין קול מותקן לשפה זו — הורד בהגדרות iOS ← נגישות ← תוכן מדובר.",
                            "No voice installed for this language — download one in iOS Settings → Accessibility → Spoken Content."))
                            .font(.caption)
                            .foregroundStyle(Palette.orange)
                    }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.repeatReminder)
                        Text(L10n.whileOffTrail)
                            .font(.caption)
                            .foregroundStyle(Palette.secondary)
                    }
                    Spacer()
                    Picker(L10n.repeatReminder, selection: Binding(
                        get: { model.settings.repeatMinutes },
                        set: { model.setRepeatMinutes($0) })) {
                        Text(L10n.none).tag(0)
                        ForEach([1, 2, 5], id: \.self) { minutes in
                            Text(L10n.everyMinutes + " "
                                 + L10n.isolate("\(minutes)") + " "
                                 + L10n.minutesShort).tag(minutes)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                Divider().overlay(Palette.divider)
                Text(L10n.permissions)
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                permissionRow(title: L10n.locationPermission,
                              value: locationPermissionText,
                              granted: model.authorizationStatus
                                  == .authorizedAlways)
                permissionRow(title: L10n.notificationsPermission,
                              value: model.notificationsAuthorized
                                  ? L10n.permissionGranted
                                  : L10n.permissionMissing,
                              granted: model.notificationsAuthorized)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Text(L10n.openIOSSettings)
                        .font(.body.bold())
                        .foregroundStyle(Palette.onTint)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Palette.tint,
                                    in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(20)
        }
        .presentationDetents([.large])
    }

    private var locationPermissionText: String {
        switch model.authorizationStatus {
        case .authorizedAlways: return L10n.alwaysLocation
        case .authorizedWhenInUse: return L10n.whileUsingLocation
        case .denied, .restricted: return L10n.locationDenied
        default: return L10n.permissionMissing
        }
    }

    private func permissionRow(title: String, value: String,
                               granted: Bool) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(Palette.text)
            Spacer()
            Text(value)
                .font(.subheadline.bold())
                .foregroundStyle(granted ? Palette.green : Palette.orange)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var aboutSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                sheetHeader(L10n.about, systemImage: "info.circle")
                Divider().overlay(Palette.divider)
                Text(L10n.appName + " · " + L10n.version + " "
                     + Self.bundleVersion)
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                Text(L10n.phase1Note)
                    .font(.body)
                    .foregroundStyle(Palette.text)
                Text(L10n.iosAlertLimit)
                    .font(.body)
                    .foregroundStyle(Palette.text)
                Text(L10n.attribution)
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
    }

    private var permissionExplanation: some View {
        VStack(alignment: .leading, spacing: 14) {
            sheetHeader(L10n.permissions, systemImage: "location.fill",
                        onClose: { model.permissionExplanationDismissed() })
            Text(L10n.locationExplanation)
                .font(.body)
                .foregroundStyle(Palette.text)
            Text(L10n.notificationExplanation)
                .font(.body)
                .foregroundStyle(Palette.text)
            Button {
                model.permissionExplanationContinued()
            } label: {
                Text(L10n.continueWord)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(Palette.green,
                                in: RoundedRectangle(cornerRadius: 16))
            }
            Button {
                model.permissionExplanationDismissed()
            } label: {
                Text(L10n.notNow)
                    .font(.body.bold())
                    .foregroundStyle(Palette.onTint)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(Palette.tint,
                                in: RoundedRectangle(cornerRadius: 14))
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .presentationDetents([.medium])
    }

    static var bundleVersion: String {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// Back-to-trail compass arrow (Android ArrowView): arrow points toward
/// the nearest trail point relative to device heading; the north marker
/// rotates opposite the heading.
struct BackToTrailArrow: View {
    let relativeBearing: Double
    let heading: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let centre = CGPoint(x: geo.size.width / 2,
                                 y: geo.size.height / 2)
            let headingRad = heading * .pi / 180
            ZStack {
                Circle()
                    .stroke(Color(red: 0.812, green: 0.847, blue: 0.859),
                            lineWidth: 2) // #CFD8DC
                    .frame(width: size - 4, height: size - 4)
                    .position(centre)
                // North marker orbits opposite the heading.
                Text(L10n.isHebrew ? "צ" : "N")
                    .font(.system(size: size * 0.18, weight: .bold))
                    .foregroundStyle(Color(red: 0.471, green: 0.565,
                                           blue: 0.612)) // #78909C
                    .position(x: centre.x - sin(headingRad) * size * 0.39,
                              y: centre.y - cos(headingRad) * size * 0.39)
                ArrowKite()
                    .fill(color)
                    .frame(width: size, height: size)
                    .rotationEffect(.degrees(relativeBearing))
                    .position(centre)
                Circle()
                    .fill(.white)
                    .frame(width: size * 0.09, height: size * 0.09)
                    .position(centre)
            }
        }
        .accessibilityLabel(L10n.t("כיוון חזרה לשביל", "Direction back to trail"))
    }
}

/// Filled kite arrow, same proportions as Android ArrowView.
private struct ArrowKite: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.17))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.66,
                                 y: rect.minY + rect.height * 0.72))
        path.addLine(to: CGPoint(x: rect.midX,
                                 y: rect.minY + rect.height * 0.59))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.34,
                                 y: rect.minY + rect.height * 0.72))
        path.closeSubpath()
        return path
    }
}
