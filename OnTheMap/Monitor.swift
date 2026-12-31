import Foundation
import Combine
import CoreLocation
import UserNotifications
import AVFoundation
import AudioToolbox
import UIKit

// MARK: - GPS filter (port of GpsFilter.java, walking profile)

struct RawFix: Sendable {
    var lat: Double
    var lon: Double
    var accuracyM: Double
    var time: Date
    var courseDeg: Double = -1
    var speedMps: Double = -1
    var altitudeM: Double? = nil   // CLLocation.altitude, for recording
    var coord: Coord { Coord(lat: lat, lon: lon) }
}

/// Graded accuracy + outlier filter, faithful to Android v1.36:
/// accuracy <= 50 m full trust; 50-100 m degraded (accepted only when
/// plausible from the last accepted fix, never as anchor/confirmation);
/// > 100 m or unknown rejected outright. Implausible jumps are held as
/// candidates and need 3 mutually consistent fixes to confirm a new
/// place; a spike-and-return discards the candidate.
struct GpsFilter {
    static let goodAccuracyM = 50.0
    static let maxAccuracyM = 100.0
    /// Plausibility base speed, set from the activity profile.
    var baseSpeedMps = ActivityDefaults.gpsBaseSpeedMps
    private static let baseAllowanceM = 60.0
    private static let accCapM = 50.0
    private static let confirmFixes = 3
    private static let pendingMaxAgeSec = 180.0

    private var lastAccepted: RawFix?
    private var pending: [RawFix] = []
    private var lastSeen: Date = .distantPast
    private var acceptedSpeedMps = ActivityDefaults.gpsBaseSpeedMps
    private(set) var lastDecision = ""

    mutating func reset() {
        lastAccepted = nil
        pending = []
        lastSeen = .distantPast
        acceptedSpeedMps = baseSpeedMps
        lastDecision = ""
    }

    private static func accAllowance(_ f: RawFix) -> Double {
        if f.accuracyM <= 0 || f.accuracyM.isNaN { return 0 }
        return min(f.accuracyM, accCapM)
    }

    private static func plausible(_ a: RawFix, _ b: RawFix, speedMps: Double) -> Bool {
        let dt = max(0, b.time.timeIntervalSince(a.time))
        let dist = TrailMath.haversineM(a.coord, b.coord)
        let allowed = baseAllowanceM + speedMps * dt
            + accAllowance(a) + accAllowance(b)
        return dist <= allowed
    }

    private func plausibleFromAccepted(_ f: RawFix) -> Bool {
        guard let last = lastAccepted else { return false }
        var speed = baseSpeedMps
        if f.time.timeIntervalSince(last.time) <= Self.pendingMaxAgeSec {
            speed = max(speed, min(45.0, acceptedSpeedMps * 1.5))
        }
        return Self.plausible(last, f, speedMps: speed)
    }

    private func consistentTrajectory(candidate: RawFix, _ f: RawFix) -> Bool {
        guard let last = lastAccepted else { return false }
        let dt = f.time.timeIntervalSince(candidate.time)
        if dt <= 0 { return false }
        let dist = TrailMath.haversineM(candidate.coord, f.coord)
        if dist > 45.0 * dt + Self.baseAllowanceM { return false }
        if dist < 150 || dist / dt < 8.0 { return false }
        let b1 = TrailMath.bearingDeg(from: last.coord, to: candidate.coord)
        let b2 = TrailMath.bearingDeg(from: candidate.coord, to: f.coord)
        let diff = abs((b1 - b2 + 540).truncatingRemainder(dividingBy: 360) - 180)
        return diff <= 45
    }

    static func isPoor(_ f: RawFix) -> Bool {
        !(f.accuracyM > 0) || f.accuracyM.isNaN || f.accuracyM > maxAccuracyM
    }

    static func isDegraded(_ f: RawFix) -> Bool {
        f.accuracyM > goodAccuracyM && f.accuracyM <= maxAccuracyM
    }

    private mutating func accept(_ fixes: [RawFix], _ why: String) -> [RawFix] {
        if let last = fixes.last {
            let prev = fixes.count > 1 ? fixes[fixes.count - 2] : lastAccepted
            if let prev, last.time > prev.time {
                acceptedSpeedMps = TrailMath.haversineM(prev.coord, last.coord)
                    / last.time.timeIntervalSince(prev.time)
            }
            lastAccepted = last
        }
        pending = []
        lastDecision = why
        return fixes
    }

    private mutating func hold(_ f: RawFix, _ why: String) -> [RawFix] {
        pending = [f]
        lastDecision = why
        return []
    }

    mutating func offer(_ f: RawFix) -> [RawFix] {
        if f.lat.isNaN || f.lon.isNaN || abs(f.lat) > 90 || abs(f.lon) > 180 {
            lastDecision = "rejected invalid fix"
            return []
        }
        if f.time <= lastSeen {
            lastDecision = "rejected out-of-order fix"
            return []
        }
        lastSeen = f.time
        if Self.isPoor(f) {
            lastDecision = "rejected poor-accuracy fix"
            return []
        }
        if Self.isDegraded(f) {
            guard lastAccepted != nil, plausibleFromAccepted(f) else {
                lastDecision = "rejected degraded fix"
                return []
            }
            pending = []
            lastAccepted = f
            lastDecision = "accepted degraded fix"
            return [f]
        }
        if let first = pending.first,
           f.time.timeIntervalSince(first.time) > Self.pendingMaxAgeSec {
            pending = []
        }
        if lastAccepted == nil && pending.isEmpty {
            return accept([f], "accepted first fix")
        }
        if !pending.isEmpty, let lastPending = pending.last {
            let trajectory = consistentTrajectory(candidate: lastPending, f)
            let consistentWithPending =
                Self.plausible(lastPending, f, speedMps: baseSpeedMps)
                || TrailMath.haversineM(lastPending.coord, f.coord) <= 100
                || trajectory
            let backToAccepted = lastAccepted != nil && plausibleFromAccepted(f)
            if backToAccepted && !consistentWithPending {
                return accept([f], "discarded outlier, back at accepted position")
            }
            if consistentWithPending && !backToAccepted {
                pending.append(f)
                if pending.count >= Self.confirmFixes || trajectory {
                    return accept(pending, "confirmed new place")
                }
                lastDecision = "holding candidate new place"
                return []
            }
            if backToAccepted {
                return accept([f], "accepted fix consistent with accepted position")
            }
            return hold(f, "replaced outlier candidate")
        }
        if !plausibleFromAccepted(f) {
            return hold(f, "held implausible jump")
        }
        return accept([f], "accepted fix")
    }
}

// MARK: - App model / monitoring

enum MonitorStatus: Int, Sendable {
    case onTrail = 0
    case approaching = 1
    case deviated = 2
}

@MainActor
final class AppModel: NSObject, ObservableObject {
    // Settings + trail selection
    @Published var settings: AppSettings
    /// Active built-in trail, or the last built-in when a library
    /// (imported/recorded) trail is active. Use activeTrailId /
    /// activeTrailName for display and persistence keys.
    @Published private(set) var trail: BuiltinTrail
    @Published private(set) var libraryTrail: LibraryTrail?
    @Published private(set) var geometry: TrailGeometry
    let library = LibraryStore()
    let recorder = TrackRecorder()

    var activeTrailId: String { libraryTrail?.id ?? trail.id }
    var activeTrailName: String {
        libraryTrail?.name ?? trail.name(hebrew: L10n.isHebrew)
    }
    var isBuiltinActive: Bool { libraryTrail == nil }
    @Published private(set) var routePoints: [RoutePoint] = []
    @Published private(set) var computedRoute: ComputedRoute?
    @Published var thresholdM: Int = ActivityDefaults.defaultThresholdM

    // Monitoring state
    @Published private(set) var monitoring = false
    @Published private(set) var status: MonitorStatus = .onTrail
    @Published private(set) var hasFix = false
    @Published private(set) var fixCoord: Coord?
    @Published private(set) var accuracyM: Double = -1
    @Published private(set) var deviationM: Double = .nan
    @Published private(set) var nearestCoord: Coord?
    @Published private(set) var bearingToTrail: Double = 0
    @Published private(set) var headingDeg: Double?
    @Published private(set) var courseDeg: Double?
    @Published private(set) var gpsSearching = false
    @Published private(set) var gpsStale = false
    @Published private(set) var gpsDegraded = false
    @Published private(set) var lastRawAccuracyM: Double = -1
    @Published private(set) var muted = false
    @Published private(set) var alerting = false
    @Published private(set) var snapshot = RouteSnapshot()

    // UI state
    @Published var pickingPoint = false
    @Published var bannerMessage: String?
    @Published var showPermissionExplanation = false
    @Published private(set) var follow = true
    @Published private(set) var mapBearing: Double = 0
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var notificationsAuthorized = false
    /// Incremented to ask the map to recenter / fit / reset north.
    // Phase 2a: places / key points / recording / offline
    @Published private(set) var places: [TrailPlace] = []
    @Published private(set) var keyPoints: [KeyPoint] = []
    @Published var placesJSON: String = ""
    @Published var keyPointsJSON: String = ""
    @Published var recordedTrackJSON: String = ""
    @Published var trailColorHex: String = TrailColors.defaultHex
    @Published var selectedPlace: TrailPlace?
    @Published var selectedKeyPoint: KeyPoint?
    @Published private(set) var recordings: [RecordingMeta] = []
    @Published private(set) var viewingRecordingId: String?
    @Published private(set) var offlineAreas: [TileStore.Area] = []
    @Published private(set) var dynamicCacheBytes: Int64 = 0
    @Published private(set) var downloadProgress: (done: Int, total: Int)?
    @Published var pendingImport: PendingImport?
    /// GPX import/export failure shown as an alert inside the
    /// library sheet (a banner would hide behind the sheet).
    @Published var gpxErrorMessage: String?
    // Phase 2b state
    @Published private(set) var activityProfile: ActivityProfile = .walking
    @Published private(set) var calibration: TrailCalibration?
    @Published private(set) var calibrationWeight: Double = 0
    @Published private(set) var turns: [TrailTurn] = []
    @Published private(set) var nextTurn: TrailTurn?
    @Published private(set) var searchPin: SearchResult?
    @Published private(set) var searchPinCounter = 0
    @Published private(set) var fetchingPlaces = false
    @Published var placesFetchMessage: String?
    var lastAcceptedFixAt: Date? { lastAcceptedAt }
    var voiceLanguage: String {
        settings.voiceLanguage ?? (L10n.isHebrew ? "he" : "en")
    }

    struct PendingImport: Identifiable {
        let id = UUID()
        var parsed: Gpx.Parsed
        var suggestedName: String
    }

    @Published private(set) var recenterCounter = 0
    @Published private(set) var fitTrailCounter = 0
    @Published private(set) var resetNorthCounter = 0

    private var trailStates: [String: TrailSavedState]
    private var paceSession: PaceSession
    private let locationManager = CLLocationManager()
    private var gpsFilter = GpsFilter()
    private var overCount = 0
    private var confirmTask: Task<Void, Never>?
    private var staleTask: Task<Void, Never>?
    private var bannerTask: Task<Void, Never>?
    private var monitoringStartedAt: Date = .distantPast
    private var lastAcceptedAt: Date?
    private var courseSpeedMps: Double = -1
    private var courseAt: Date = .distantPast
    private var pendingStart = false
    private var lastAlertAt: Date = .distantPast
    private var audioPlayer: AVAudioPlayer?
    private var lastPaceSaveAt: Date = .distantPast
    private var alertedTurnProgress: Double?
    private var announcedKeyPointId: String?
    private var arrivalAnnounced = false

    private static let alertNotificationId = "onthemap.offtrail"
    private static let repeatNotificationId = "onthemap.offtrail.repeat"
    private static let backNotificationId = "onthemap.backontrail"

    override init() {
        let loadedSettings = Persistence.loadSettings()
        settings = loadedSettings
        trailStates = Persistence.loadTrailStates()
        paceSession = Persistence.loadPaceSession()
        let initialTrail = BuiltinTrail.byId(loadedSettings.selectedTrailId)
        trail = initialTrail
        geometry = TrailGeometry(trail: initialTrail)
        super.init()
        // Phase 2a: restore a library trail selection if that was
        // active; unknown/deleted id falls back to the built-in above.
        if let lib = library.trail(id: loadedSettings.selectedTrailId),
           let loaded = library.loadGeometry(for: lib) {
            libraryTrail = lib
            geometry = TrailGeometry(polylines: loaded.polylines,
                                     elevations: loaded.elevations)
        } else if BuiltinTrail.all.contains(where: {
            $0.id == loadedSettings.selectedTrailId
        }) == false {
            settings.selectedTrailId = initialTrail.id
            Persistence.saveSettings(settings)
        }
        recordings = recorder.listRecordings()
        refreshOfflineState()
        libraryCancellable = library.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 3
        locationManager.headingFilter = 5
        locationManager.activityType = .fitness
        locationManager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = locationManager.authorizationStatus
        UNUserNotificationCenter.current().delegate = self
        loadTrailState()
        loadAnnotations()
        refreshNotificationAuthorization()
    }

    // MARK: Trail + route state

    private func loadTrailState() {
        let saved = trailStates[activeTrailId] ?? TrailSavedState()
        routePoints = saved.routePoints
        activityProfile = ActivityProfile.of(saved.activityId)
        gpsFilter.baseSpeedMps = activityProfile.gpsBaseSpeedMps
        thresholdM = (saved.thresholdManual == true ? saved.thresholdM : nil)
            ?? saved.thresholdM ?? activityProfile.defaultThresholdM
        calibration = saved.calibration.flatMap {
            $0.trailId == activeTrailId && !$0.expired(now: Date())
                ? $0 : nil
        }
        calibrationWeight = 0
        alertedTurnProgress = nil
        announcedKeyPointId = nil
        arrivalAnnounced = false
        trailColorHex = libraryTrail?.colorHex
            ?? saved.colorHex ?? TrailColors.defaultHex
        recomputeRoute()
        if !monitoring {
            snapshot = computedRoute.map {
                PaceEngine.staticSnapshot(route: $0,
                                          profile: activityProfile) }
                ?? RouteSnapshot()
        }
    }

    private func saveTrailState() {
        var saved = trailStates[activeTrailId] ?? TrailSavedState()
        saved.routePoints = routePoints
        saved.hasStoredPoints = true
        saved.thresholdM = thresholdM
        saved.activityId = activityProfile.id
        saved.calibration = calibration
        saved.colorHex = trailColorHex == TrailColors.defaultHex
            ? nil : trailColorHex
        trailStates[activeTrailId] = saved
        Persistence.saveTrailStates(trailStates)
    }

    private func recomputeRoute() {
        computedRoute = RouteComputer.compute(points: routePoints, geometry: geometry)
        turns = computedRoute.map {
            TurnEngine.turns(coords: $0.path.coords, cumM: $0.path.cumM)
        } ?? []
        nextTurn = nil
        alertedTurnProgress = nil
        if let route = computedRoute {
            routePoints = route.points
        }
        refreshAnnotationJSON()
    }

    func selectTrail(_ newTrail: BuiltinTrail) {
        if libraryTrail == nil, newTrail.id == trail.id { return }
        if monitoring {
            showBanner(L10n.stopMonitoringToChangeTrail)
            return
        }
        trail = newTrail
        libraryTrail = nil
        geometry = TrailGeometry(trail: newTrail)
        finishTrailSwitch(id: newTrail.id)
    }

    func selectLibraryTrail(_ lib: LibraryTrail) {
        if lib.id == activeTrailId { return }
        if monitoring {
            showBanner(L10n.stopMonitoringToChangeTrail)
            return
        }
        guard let loaded = library.loadGeometry(for: lib) else {
            showBanner(L10n.t("לא הצלחתי לטעון את השביל",
                              "Could not load the trail"))
            return
        }
        libraryTrail = lib
        geometry = TrailGeometry(polylines: loaded.polylines,
                                 elevations: loaded.elevations)
        finishTrailSwitch(id: lib.id)
    }

    private func finishTrailSwitch(id: String) {
        settings.selectedTrailId = id
        Persistence.saveSettings(settings)
        hasFix = false
        fixCoord = nil
        deviationM = .nan
        nearestCoord = nil
        status = .onTrail
        selectedPlace = nil
        selectedKeyPoint = nil
        viewingRecordingId = nil
        recordedTrackJSON = ""
        loadTrailState()
        loadAnnotations()
        fitTrailCounter += 1
    }

    func setTrailColor(_ hex: String) {
        trailColorHex = TrailColors.normalize(hex)
        if let lib = libraryTrail {
            _ = library.setColor(id: lib.id, colorHex: trailColorHex)
            libraryTrail = library.trail(id: lib.id)
        }
        saveTrailState()
    }

    func renameLibraryTrail(id: String, name: String) {
        if library.rename(id: id, name: name), id == activeTrailId {
            libraryTrail = library.trail(id: id)
        }
    }

    func deleteLibraryTrail(id: String) {
        let wasActive = id == activeTrailId
        _ = library.delete(id: id)
        if wasActive {
            libraryTrail = nil
            geometry = TrailGeometry(trail: trail)
            finishTrailSwitch(id: trail.id)
        }
    }

    // MARK: Places / key points (Phase 2a)

    private func loadAnnotations() {
        if libraryTrail == nil {
            places = TrailAnnotation.annotatingAlongTrail(
                PlacesLoader.load(builtinId: trail.id), geometry: geometry)
            keyPoints = TrailAnnotation.annotatingViewCoords(
                TrailAnnotation.annotatingAlongTrail(
                    KeyPointsLoader.load(builtinId: trail.id),
                    geometry: geometry),
                geometry: geometry)
        } else {
            // Imported trails: places fetched online via Overpass
            // (Places sheet button), stored on device afterwards.
            places = TrailAnnotation.annotatingAlongTrail(
                OverpassPlaces.loadStored(trailId: activeTrailId),
                geometry: geometry)
            keyPoints = []
        }
        refreshAnnotationJSON()
    }

    func refreshAnnotationJSON() {
        if settings.showPlaces, !places.isEmpty {
            if let route = computedRoute,
               let annotator = TrailAnnotation.RouteAnnotator(
                   geometry: geometry, route: route) {
                let annotated = TrailAnnotation.annotatingSegmentProgress(
                    places, annotator: annotator)
                placesJSON = PlacesMapJSON.string(annotated.filter {
                    guard let p = $0.segmentProgressM else { return false }
                    return p >= -500 && p <= route.totalM + 500
                })
            } else {
                placesJSON = PlacesMapJSON.string(places)
            }
        } else {
            placesJSON = ""
        }
        if settings.showKeyPoints, !keyPoints.isEmpty {
            if let route = computedRoute,
               let annotator = TrailAnnotation.RouteAnnotator(
                   geometry: geometry, route: route) {
                let annotated = TrailAnnotation.annotatingSegmentProgress(
                    keyPoints, annotator: annotator)
                keyPointsJSON = KeyPointsMapJSON.string(
                    annotated.filter {
                        guard let p = $0.segmentProgressM else { return false }
                        return p >= -300 && p <= route.totalM + 300
                    }, segmentDefined: true)
            } else {
                keyPointsJSON = KeyPointsMapJSON.string(
                    keyPoints, segmentDefined: false)
            }
        } else {
            keyPointsJSON = ""
        }
    }

    func placeTapped(id: String) {
        selectedPlace = places.first(where: { $0.id == id })
    }

    func keyPointTapped(id: String) {
        selectedKeyPoint = keyPoints.first(where: { $0.id == id })
    }

    func setShowPlaces(_ on: Bool) {
        settings.showPlaces = on
        Persistence.saveSettings(settings)
        refreshAnnotationJSON()
    }

    func setShowKeyPoints(_ on: Bool) {
        settings.showKeyPoints = on
        Persistence.saveSettings(settings)
        refreshAnnotationJSON()
    }

    func setRecordTrack(_ on: Bool) {
        settings.recordTrack = on
        Persistence.saveSettings(settings)
    }

    // MARK: GPX import / export (Phase 2a)

    /// Read a GPX file (security-scoped) and stage it for the name
    /// prompt. Returns false when the file cannot be parsed.
    @discardableResult
    func stageGpxImport(url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let parsed = Gpx.parse(text) else {
            gpxErrorMessage = L10n.t(
                "ייבוא נכשל: קובץ GPX לא תקין",
                "Import failed: not a valid GPX file")
            return false
        }
        let suggested = parsed.name
            ?? LibraryStore.nameFromFileName(url.lastPathComponent)
            ?? L10n.t("מסלול GPX מיובא", "Imported GPX route")
        pendingImport = PendingImport(parsed: parsed,
                                      suggestedName: suggested)
        return true
    }

    func confirmGpxImport(name: String) {
        guard let pending = pendingImport else { return }
        pendingImport = nil
        guard let lib = library.addTrail(
            name: name, polylines: pending.parsed.polylines,
            elevations: pending.parsed.elevations, source: .gpx,
            fallbackName: L10n.t("מסלול GPX מיובא",
                                 "Imported GPX route")) else {
            gpxErrorMessage = L10n.t("ייבוא נכשל", "Import failed")
            return
        }
        selectLibraryTrail(lib)
        showBanner(L10n.t("השביל יובא", "Trail imported"))
    }

    func cancelGpxImport() { pendingImport = nil }

    /// GPX 1.1 of the active trail + route points + key points,
    /// written to a temp file for the share sheet.
    func makeTrailExportFile() -> URL? {
        let keyWaypoints = keyPoints.map { kp in
            Gpx.Waypoint(name: kp.nameHe, coord: kp.coord, ele: nil,
                         description: kp.explanationHe,
                         question: kp.questionHe ?? "",
                         answer: kp.answerHe ?? "",
                         sourceUrl: kp.sourceURL ?? "")
        }
        let text = Gpx.export(trailName: activeTrailName,
                              polylines: geometry.polylines,
                              elevations: geometry.elevations,
                              routePoints: routePoints,
                              keyPoints: keyWaypoints)
        let safe = activeTrailName.replacingOccurrences(
            of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(safe + ".gpx")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            gpxErrorMessage = L10n.t("ייצוא GPX נכשל",
                                     "GPX export failed")
            return nil
        }
    }

    // MARK: Recordings (Phase 2a)

    func refreshRecordings() {
        recordings = recorder.listRecordings()
    }

    func viewRecording(_ meta: RecordingMeta) {
        viewingRecordingId = meta.id
        recordedTrackJSON = Self.recordedJSON(
            segments: TrackRecorder.segments(recorder.loadFixes(meta)))
    }

    func clearViewedRecording() {
        viewingRecordingId = nil
        if !monitoring { recordedTrackJSON = "" }
    }

    func deleteRecording(_ meta: RecordingMeta) {
        if viewingRecordingId == meta.id { clearViewedRecording() }
        _ = recorder.delete(meta)
        refreshRecordings()
        showBanner(L10n.t("ההקלטה נמחקה", "Recording deleted"))
    }

    func makeRecordingExportFile(_ meta: RecordingMeta) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                TrackRecorder.gpxFileName(startedAt: meta.startedAt))
        do {
            try recorder.gpxString(
                name: L10n.t("הקלטה", "Recording"), for: meta)
                .write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    func addRecordingAsTrail(_ meta: RecordingMeta, name: String) {
        let data = TrackRecorder.polylinesAndElevations(
            recorder.loadFixes(meta))
        guard let lib = library.addTrail(
            name: name, polylines: data.polylines,
            elevations: data.elevations, source: .recording,
            fallbackName: L10n.t("הקלטה", "Recording")) else {
            showBanner(L10n.t("אין מספיק נקודות בהקלטה",
                              "Not enough points in the recording"))
            return
        }
        selectLibraryTrail(lib)
    }

    private static func recordedJSON(
        segments: [[RecordedFix]]) -> String {
        let segs: [[[Double]]] = segments.map { seg in
            seg.map { [$0.lon, $0.lat] }
        }.filter { $0.count > 1 }
        var obj: [String: Any] = ["segments": segs, "gaps": []]
        if let first = segments.first?.first {
            obj["start"] = [first.lon, first.lat]
        }
        if let last = segments.last?.last {
            obj["head"] = [last.lon, last.lat]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    private func refreshLiveRecordedJSON() {
        guard recorder.isRecording else { return }
        recordedTrackJSON = Self.recordedJSON(
            segments: TrackRecorder.segments(recorder.fixes))
    }

    // MARK: Offline maps (Phase 2a)

    func refreshOfflineState() {
        offlineAreas = TileStore.shared.listAreas()
        dynamicCacheBytes = TileStore.shared.dynamicSizeBytes()
    }

    /// Corridor points: defined route path when available, else the
    /// whole active trail geometry.
    var corridorCoords: [Coord] {
        if let route = computedRoute { return route.path.coords }
        return geometry.polylines.flatMap { $0 }
    }

    func offlinePlan(modes: Set<MapBaseMode>) throws -> TileStore.Plan {
        try TileStore.shared.planCorridor(points: corridorCoords,
                                          modes: modes)
    }

    private var downloadTask: Task<Void, Never>?
    private var libraryCancellable: AnyCancellable?

    func startOfflineDownload(name: String, plan: TileStore.Plan) {
        downloadTask?.cancel()
        downloadProgress = (0, plan.tiles.count)
        downloadTask = Task { @MainActor [weak self] in
            do {
                let result = try await TileStore.shared.downloadArea(
                    name: name, plan: plan,
                    progress: { done, total, _ in
                        Task { @MainActor [weak self] in
                            self?.downloadProgress = (done, total)
                        }
                    })
                self?.downloadProgress = nil
                self?.refreshOfflineState()
                self?.showBanner(result.cancelled
                    ? L10n.t("ההורדה בוטלה — נשמר מה שירד",
                             "Download cancelled — partial area kept")
                    : L10n.t("המפה הלא־מקוונת מוכנה",
                             "Offline map ready"))
            } catch {
                self?.downloadProgress = nil
                self?.refreshOfflineState()
                self?.showBanner(L10n.t(
                    "ההורדה נכשלה — בדוק חיבור לאינטרנט",
                    "Download failed — check internet connection"))
            }
        }
    }

    func cancelOfflineDownload() {
        downloadTask?.cancel()
    }

    func deleteOfflineArea(id: String) {
        _ = TileStore.shared.deleteArea(id: id)
        refreshOfflineState()
    }

    func clearDynamicTileCache() {
        _ = TileStore.shared.clearDynamic()
        refreshOfflineState()
    }

    func setThreshold(_ metres: Int) {
        thresholdM = metres
        var saved = trailStates[activeTrailId] ?? TrailSavedState()
        saved.thresholdManual = true
        trailStates[activeTrailId] = saved
        saveTrailState()
    }

    /// Back to the activity default threshold for this trail.
    func resetThresholdToActivityDefault() {
        var saved = trailStates[activeTrailId] ?? TrailSavedState()
        saved.thresholdManual = false
        trailStates[activeTrailId] = saved
        thresholdM = activityProfile.defaultThresholdM
        saveTrailState()
    }

    var thresholdIsManual: Bool {
        trailStates[activeTrailId]?.thresholdManual == true
            || (trailStates[activeTrailId]?.thresholdM != nil
                && thresholdM != activityProfile.defaultThresholdM)
    }

    func setActivityProfile(_ profile: ActivityProfile) {
        let wasManual = thresholdIsManual
        activityProfile = profile
        gpsFilter.baseSpeedMps = profile.gpsBaseSpeedMps
        if !wasManual {
            thresholdM = profile.defaultThresholdM
        }
        saveTrailState()
        if !monitoring, let route = computedRoute {
            snapshot = PaceEngine.staticSnapshot(route: route,
                                                 profile: profile)
        }
        DiagLog.log("activity profile \(profile.id) trail \(activeTrailId)")
    }

    // MARK: Calibration ("I am on the trail")

    /// Calibrate from the current fix. Refused beyond 75 m (Android).
    func calibrateNow() {
        guard hasFix, let fix = fixCoord, let nearest = nearestCoord,
              !deviationM.isNaN else {
            showBanner(L10n.t("אין מיקום מדויק עדיין",
                              "No accurate location yet"))
            return
        }
        // deviationM may already include an old calibration; measure
        // the raw offset from the mapped line again.
        let raw = geometry.nearest(to: fix)
        guard let rawPoint = raw.point else { return }
        _ = nearest
        if raw.distanceM > TrailCalibration.maxOffsetM {
            showBanner(L10n.t(
                "רחוק מדי מהשביל לכיול (מעל 75 מטר)",
                "Too far from the trail to calibrate (over 75 m)"))
            return
        }
        calibration = TrailCalibration.fromFix(
            trailId: activeTrailId, fix: fix, nearest: rawPoint,
            now: Date())
        calibrationWeight = 1
        saveTrailState()
        DiagLog.log("calibration set offset "
            + String(format: "%.0f", calibration?.offsetM ?? 0) + " m")
        showBanner(L10n.t("הכיול נשמר — אתה על השביל",
                          "Calibration saved — you are on the trail"))
    }

    func clearCalibration() {
        calibration = nil
        calibrationWeight = 0
        saveTrailState()
        DiagLog.log("calibration cleared")
        showBanner(L10n.t("הכיול בוטל", "Calibration cleared"))
    }

    // MARK: Search pin + imported places

    func showSearchResult(_ result: SearchResult) {
        searchPin = result
        searchPinCounter += 1
    }

    func clearSearchPin() {
        searchPin = nil
        searchPinCounter += 1
    }

    func addSearchResultAsRoutePoint(_ result: SearchResult) {
        addRoutePoint(at: result.coord)
        if let index = routePoints.indices.min(by: {
            TrailMath.haversineM(routePoints[$0].coord, result.coord)
                < TrailMath.haversineM(routePoints[$1].coord, result.coord)
        }), !result.name.isEmpty {
            routePoints[index].name = result.name
            saveTrailState()
            recomputeRoute()
        }
    }

    func fetchImportedPlaces() {
        guard libraryTrail != nil, !fetchingPlaces else { return }
        fetchingPlaces = true
        placesFetchMessage = nil
        let trailId = activeTrailId
        let polylines = geometry.polylines
        let geo = geometry
        Task { @MainActor [weak self] in
            do {
                let found = try await OverpassPlaces.fetch(
                    polylines: polylines, geometry: geo)
                OverpassPlaces.store(found, trailId: trailId)
                guard let self else { return }
                self.fetchingPlaces = false
                if self.activeTrailId == trailId {
                    self.loadAnnotations()
                }
                self.placesFetchMessage = L10n.t(
                    "נטענו \(found.count) מקומות",
                    "Loaded \(found.count) places")
                DiagLog.log("overpass places \(found.count) for \(trailId)")
            } catch {
                guard let self else { return }
                self.fetchingPlaces = false
                self.placesFetchMessage = L10n.t(
                    "טעינת המקומות נכשלה — בדוק חיבור לאינטרנט",
                    "Loading places failed — check internet connection")
                DiagLog.log("overpass places failed")
            }
        }
    }

    // MARK: Voice settings

    func setVoiceGuidance(_ on: Bool) {
        settings.voiceGuidance = on
        Persistence.saveSettings(settings)
    }

    func setVoiceLanguage(_ language: String) {
        settings.voiceLanguage = language
        Persistence.saveSettings(settings)
    }

    func setTurnVibrate(_ on: Bool) {
        settings.turnVibrate = on
        Persistence.saveSettings(settings)
    }

    func speakGuidance(_ text: String) {
        guard settings.voiceGuidance, !text.isEmpty else { return }
        VoiceGuide.shared.speak(text, language: voiceLanguage)
    }

    func addRoutePoint(at tapped: Coord) {
        let nearest = geometry.nearest(to: tapped)
        guard let projected = nearest.point else { return }
        routePoints = RouteComputer.insertSorted(
            RoutePoint(lat: projected.lat, lon: projected.lon, snapped: true),
            into: routePoints, geometry: geometry)
        saveTrailState()
        recomputeRoute()
        saveTrailState()
        if !monitoring {
            snapshot = computedRoute.map {
                PaceEngine.staticSnapshot(route: $0,
                                          profile: activityProfile) }
                ?? RouteSnapshot()
        }
        pickingPoint = false
        showBanner(L10n.t("נוספה נקודה", "Point added"))
    }

    func deleteRoutePoint(id: String) {
        routePoints.removeAll { $0.id == id }
        saveTrailState()
        recomputeRoute()
        if !monitoring {
            snapshot = computedRoute.map {
                PaceEngine.staticSnapshot(route: $0,
                                          profile: activityProfile) }
                ?? RouteSnapshot()
        }
    }

    func clearRoutePoints() {
        routePoints = []
        saveTrailState()
        recomputeRoute()
        snapshot = RouteSnapshot()
        showBanner(L10n.pointsDeleted)
    }

    func resetPace() {
        paceSession = PaceSession()
        Persistence.savePaceSession(paceSession)
    }

    // MARK: Settings

    func setBaseMode(_ mode: MapBaseMode) {
        settings.baseMode = mode
        Persistence.saveSettings(settings)
    }

    func setHeadingUp(_ up: Bool) {
        settings.headingUp = up
        Persistence.saveSettings(settings)
    }

    func setSoundOn(_ on: Bool) {
        settings.soundOn = on
        Persistence.saveSettings(settings)
    }

    func setVibrateOn(_ on: Bool) {
        settings.vibrateOn = on
        Persistence.saveSettings(settings)
    }

    func setRepeatMinutes(_ minutes: Int) {
        settings.repeatMinutes = minutes
        Persistence.saveSettings(settings)
        if alerting {
            scheduleRepeatNotification()
        }
    }

    // MARK: Map callbacks

    func mapTapped(lat: Double, lon: Double) {
        if pickingPoint {
            addRoutePoint(at: Coord(lat: lat, lon: lon))
        }
    }

    func followChanged(_ following: Bool) {
        follow = following
    }

    func mapBearingChanged(_ bearing: Double) {
        mapBearing = bearing
    }

    /// Topo/satellite tile load failed (once per switch-on, from JS).
    func tileError(topo: Bool) {
        showBanner(topo ? L10n.topoTilesError : L10n.satelliteTilesError)
    }

    func requestRecenter() {
        follow = true
        recenterCounter += 1
    }

    func requestResetNorth() {
        resetNorthCounter += 1
    }

    func requestFitTrail() {
        fitTrailCounter += 1
    }

    /// Heading-up source, as Android: GPS course while monitoring,
    /// moving and fresh; otherwise compass heading.
    var orientationBearing: Double? {
        if let courseDeg, monitoring, !gpsSearching, !gpsStale,
           courseSpeedMps >= 0.6,
           Date().timeIntervalSince(courseAt) < 25 {
            return courseDeg
        }
        return headingDeg
    }

    // MARK: Permission flow

    func refreshNotificationAuthorization() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let authorized = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
            Task { @MainActor in
                self.notificationsAuthorized = authorized
            }
        }
    }

    /// Start button. Location is requested only here, after the in-app
    /// explanation when permission has not been granted yet. Monitoring
    /// never auto-starts on screen entry.
    func startMonitoringTapped() {
        if monitoring { return }
        switch authorizationStatus {
        case .notDetermined:
            pendingStart = true
            showPermissionExplanation = true
        case .denied, .restricted:
            showBanner(L10n.locationDenied + " — " + L10n.openIOSSettings)
        case .authorizedWhenInUse:
            pendingStart = true
            showPermissionExplanation = true
        case .authorizedAlways:
            requestNotificationsThenStart()
        @unknown default:
            pendingStart = true
            showPermissionExplanation = true
        }
    }

    /// User pressed Continue on the explanation sheet.
    func permissionExplanationContinued() {
        showPermissionExplanation = false
        requestNotifications()
        switch authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            // Ask for the Always upgrade so alerts work screen-off.
            // iOS may defer this prompt; monitoring starts either way.
            locationManager.requestAlwaysAuthorization()
            if pendingStart { beginMonitoring() }
        case .authorizedAlways:
            if pendingStart { beginMonitoring() }
        default:
            break
        }
    }

    func permissionExplanationDismissed() {
        showPermissionExplanation = false
        pendingStart = false
    }

    private func requestNotificationsThenStart() {
        requestNotifications()
        beginMonitoring()
    }

    private func requestNotifications() {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { granted, _ in
                Task { @MainActor in
                    self.notificationsAuthorized = granted
                }
            }
    }

    // MARK: Monitoring lifecycle

    private func beginMonitoring() {
        pendingStart = false
        if monitoring { return }
        monitoring = true
        muted = false
        alerting = false
        overCount = 0
        status = .onTrail
        hasFix = false
        gpsSearching = true
        gpsStale = false
        gpsDegraded = false
        monitoringStartedAt = Date()
        lastAcceptedAt = nil
        courseDeg = nil
        courseSpeedMps = -1
        courseAt = .distantPast
        locationManager.distanceFilter = 0
        gpsFilter.reset()
        startStaleMonitor()
        // Background location: requires UIBackgroundModes=location in
        // Info.plist and (for reliable screen-off alerts) Always
        // authorization. The blue indicator is shown by iOS.
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.showsBackgroundLocationIndicator = true
        if settings.recordTrack {
            _ = recorder.start(trailId: activeTrailId)
            viewingRecordingId = nil
            recordedTrackJSON = ""
        }
        locationManager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }
        DiagLog.log("monitoring started trail \(activeTrailId) profile \(activityProfile.id)")
        showBanner(L10n.monitoringStarted)
    }

    func stopMonitoring() {
        monitoring = false
        if recorder.isRecording {
            _ = recorder.stop()
            refreshRecordings()
        }
        pendingStart = false
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        confirmTask?.cancel()
        confirmTask = nil
        staleTask?.cancel()
        staleTask = nil
        stopAlertTone()
        alerting = false
        muted = false
        overCount = 0
        status = .onTrail
        gpsSearching = false
        gpsStale = false
        cancelRepeatNotification()
        Persistence.savePaceSession(paceSession)
        snapshot = computedRoute.map {
                PaceEngine.staticSnapshot(route: $0,
                                          profile: activityProfile) }
            ?? RouteSnapshot()
        DiagLog.log("monitoring stopped")
        showBanner(L10n.monitoringOff)
    }

    func toggleMute() {
        muted.toggle()
        if muted {
            // Mute stops the current tone and the repeat reminders;
            // the initial alert itself is never muted (Android).
            stopAlertTone()
            cancelRepeatNotification()
            showBanner(L10n.remindersMuted)
        } else if alerting {
            scheduleRepeatNotification()
        }
    }

    /// Android searching/stale semantics: searching when there is no
    /// accepted fix yet or the last accepted fix is over 45 s old;
    /// stale after 120 s without an accepted fix.
    private func startStaleMonitor() {
        staleTask?.cancel()
        staleTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, self.monitoring else { return }
                let reference = self.lastAcceptedAt ?? self.monitoringStartedAt
                let age = Date().timeIntervalSince(reference)
                if age > 120 {
                    self.gpsStale = true
                    self.gpsSearching = true
                } else if self.lastAcceptedAt != nil, age > 45,
                          self.gpsDegraded {
                    self.gpsSearching = true
                }
            }
        }
    }

    // MARK: Fix processing (Android MonitorService.processFix)

    private func processRawFix(_ raw: RawFix) {
        lastRawAccuracyM = raw.accuracyM
        let accepted = gpsFilter.offer(raw)
        if accepted.isEmpty {
            // Poor/held fix: keep last good numbers. Searching only
            // when there is no accepted fix yet or it is over 45 s old
            // (one poor fix does not flip the UI, as Android).
            let age = lastAcceptedAt.map { raw.time.timeIntervalSince($0) }
            if !hasFix || (age ?? .greatestFiniteMagnitude) > 45 {
                gpsSearching = true
            }
            if (age ?? 0) > 120 {
                gpsStale = true
            }
            return
        }
        for fix in accepted {
            processAcceptedFix(fix)
        }
    }

    private func processAcceptedFix(_ fix: RawFix) {
        if recorder.isRecording,
           recorder.onFix(RecordedFix(rawFix: fix, ele: fix.altitudeM)) {
            refreshLiveRecordedJSON()
        }
        var nearest = geometry.nearest(to: fix.coord)
        if let calibration, calibration.trailId == activeTrailId {
            let applied = calibration.apply(fix: fix.coord,
                                            nearest: nearest,
                                            now: fix.time)
            nearest = applied.nearest
            calibrationWeight = applied.weight
        } else {
            calibrationWeight = 0
        }
        hasFix = true
        gpsSearching = false
        gpsStale = false
        gpsDegraded = GpsFilter.isDegraded(fix)
        lastAcceptedAt = fix.time
        fixCoord = fix.coord
        accuracyM = fix.accuracyM
        if fix.courseDeg >= 0 {
            courseDeg = fix.courseDeg
            courseSpeedMps = fix.speedMps
            courseAt = fix.time
        }
        guard nearest.isValid, let nearestPoint = nearest.point else { return }
        deviationM = nearest.distanceM
        nearestCoord = nearestPoint
        bearingToTrail = nearest.bearingDeg

        if let route = computedRoute {
            let sig = PaceEngine.signature(trailId: activeTrailId, points: routePoints)
            snapshot = PaceEngine.onFix(route: route, signature: sig,
                                        session: &paceSession,
                                        lat: fix.lat, lon: fix.lon,
                                        now: fix.time,
                                        profile: activityProfile)
            updateTurnGuidance(route: route)
            if fix.time.timeIntervalSince(lastPaceSaveAt) > 15 {
                lastPaceSaveAt = fix.time
                Persistence.savePaceSession(paceSession)
            }
        }

        let effective = TrailMath.effectiveDeviationM(
            distanceM: nearest.distanceM, accuracyM: fix.accuracyM)
        if effective > Double(thresholdM) {
            overCount += 1
            let unambiguous = effective > Double(thresholdM) * 4 && effective > 500
            if !alerting && (overCount >= 2 || unambiguous) {
                confirmTask?.cancel()
                confirmTask = nil
                alerting = true
                status = .deviated
                fireAlert(isRepeat: false)
            } else if alerting {
                status = .deviated
                // Repeat backstop on the fix path when notifications
                // cannot carry the repeat (denied permission).
                if !notificationsAuthorized, settings.repeatMinutes > 0, !muted,
                   Date().timeIntervalSince(lastAlertAt)
                       >= Double(settings.repeatMinutes) * 60 {
                    fireAlert(isRepeat: true)
                }
            } else {
                status = .approaching
                scheduleConfirm()
            }
        } else {
            overCount = 0
            confirmTask?.cancel()
            confirmTask = nil
            if alerting {
                alerting = false
                muted = false
                confirmBackOnTrail()
            }
            status = effective > Double(thresholdM) * 0.6 ? .approaching : .onTrail
        }
        // GPS effort tiers (Android): densest while deviated/searching,
        // relaxed on trail. iOS has no min-time, so distanceFilter is
        // the approximation.
        locationManager.distanceFilter = status == .deviated ? 0
            : (status == .approaching ? 3 : 5)
    }

    /// Turn banner/vibration/voice, key-point and arrival voice
    /// (Android TurnEngine + VoiceGuide). Fires once per turn.
    private func updateTurnGuidance(route: ComputedRoute) {
        guard snapshot.progressKnown, !snapshot.farFromRoute else {
            nextTurn = nil
            return
        }
        let progress = snapshot.doneM
        nextTurn = TurnEngine.nextTurn(turns, progressM: progress)
        if let turn = nextTurn {
            let distance = turn.progressM - progress
            if monitoring, distance <= TurnEngine.alertDistanceM,
               distance > -10, alertedTurnProgress != turn.progressM {
                alertedTurnProgress = turn.progressM
                if settings.turnVibrate {
                    // Right = one long pulse, left = two short
                    // (Android patternFor), approximated with haptics.
                    let generator = UIImpactFeedbackGenerator(style: .heavy)
                    generator.impactOccurred()
                    if turn.direction < 0 {
                        DispatchQueue.main.asyncAfter(
                            deadline: .now() + 0.3) {
                            UIImpactFeedbackGenerator(style: .heavy)
                                .impactOccurred()
                        }
                    }
                }
                speakGuidance(VoiceGuide.turnText(
                    direction: turn.direction,
                    distanceM: max(0, distance), fork: turn.isFork,
                    hebrew: voiceLanguage == "he"))
                DiagLog.log("turn alert dir \(turn.direction) at "
                    + String(format: "%.0f", turn.progressM))
            }
        }
        if monitoring, settings.voiceGuidance {
            if let kp = keyPoints.first(where: {
                guard let along = $0.alongTrailM else { return false }
                let ahead = along - progress
                return ahead > 0 && ahead <= 50
            }), announcedKeyPointId != kp.id {
                announcedKeyPointId = kp.id
                speakGuidance(VoiceGuide.simpleText(
                    kind: "keypoint", hebrew: voiceLanguage == "he"))
            }
            if !arrivalAnnounced, snapshot.remainM <= 30,
               route.totalM > 100 {
                arrivalAnnounced = true
                speakGuidance(VoiceGuide.simpleText(
                    kind: "arrival", hebrew: voiceLanguage == "he"))
            }
        }
    }

    /// First over-threshold fix: confirm after 6 s even if no second
    /// fix arrives (stationary), unless GPS became searching/degraded.
    private func scheduleConfirm() {
        if confirmTask != nil { return }
        confirmTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.confirmTask = nil
            guard self.monitoring, !self.alerting,
                  !self.gpsSearching, !self.gpsStale,
                  !self.gpsDegraded, self.hasFix else { return }
            let effective = TrailMath.effectiveDeviationM(
                distanceM: self.deviationM, accuracyM: self.accuracyM)
            if effective > Double(self.thresholdM) {
                self.alerting = true
                self.status = .deviated
                self.fireAlert(isRepeat: false)
            }
        }
    }

    // MARK: Alerts

    private func fireAlert(isRepeat: Bool) {
        lastAlertAt = Date()
        let distanceText = L10n.formatDistance(deviationM)
        var directionText = L10n.directionToTrailText(
            distanceM: deviationM, bearing: bearingToTrail)
        if isRepeat {
            directionText += " · " + L10n.reminder
        }
        showBanner(L10n.youLeftTheTrail + " · " + distanceText)
        // The initial alert always fires, even if reminders were muted
        // beforehand; mute suppresses only repeats (Android).
        if !isRepeat || !muted {
            postNotification(
                id: Self.alertNotificationId,
                title: L10n.youLeftTheTrail + ": " + distanceText,
                body: directionText,
                sound: settings.soundOn)
            if settings.vibrateOn {
                AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
            if settings.soundOn {
                playAlertTone()
            }
        }
        if !isRepeat {
            scheduleRepeatNotification()
            speakGuidance(VoiceGuide.deviationText(
                deviationM: deviationM, bearingDeg: bearingToTrail,
                hebrew: voiceLanguage == "he"))
            DiagLog.log("off-trail alert deviation "
                + String(format: "%.0f", deviationM) + " m")
        }
    }

    private func confirmBackOnTrail() {
        stopAlertTone()
        cancelRepeatNotification()
        showBanner(L10n.backOnTrail)
        postNotification(id: Self.backNotificationId,
                         title: L10n.backOnTrail,
                         body: activeTrailName,
                         sound: false)
        if settings.vibrateOn {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        speakGuidance(VoiceGuide.simpleText(
            kind: "back", hebrew: voiceLanguage == "he"))
        DiagLog.log("back on trail")
    }

    private func postNotification(id: String, title: String, body: String, sound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound {
            content.sound = .default
        }
        content.interruptionLevel = .timeSensitive
        let request = UNNotificationRequest(identifier: id, content: content,
                                            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Repeat reminder while still deviated. A repeating local
    /// notification is the iOS equivalent of Android's exact alarm:
    /// it fires screen-off even if the app process is suspended.
    /// Cancelled on back-on-trail, mute and stop.
    private func scheduleRepeatNotification() {
        cancelRepeatNotification()
        guard alerting, !muted, settings.repeatMinutes > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = L10n.youLeftTheTrail + ": "
            + L10n.formatDistance(deviationM)
        content.body = L10n.directionToTrailText(
            distanceM: deviationM, bearing: bearingToTrail)
            + " · " + L10n.reminder
        if settings.soundOn {
            content.sound = .default
        }
        content.interruptionLevel = .timeSensitive
        let interval = max(60.0, Double(settings.repeatMinutes) * 60.0)
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: interval, repeats: true)
        let request = UNNotificationRequest(
            identifier: Self.repeatNotificationId, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    private func cancelRepeatNotification() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: [Self.repeatNotificationId])
    }

    /// Short generated two-tone alert sound (no audio file needed).
    /// In the background the notification sound is the reliable path;
    /// iOS caps notification sounds at about 30 seconds.
    private func playAlertTone() {
        let sampleRate = 44100.0
        let duration = 0.9
        let frames = Int(sampleRate * duration)
        var data = Data()
        // Minimal WAV header (PCM16 mono).
        let byteCount = frames * 2
        func appendLE32(_ v: UInt32) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
        }
        func appendLE16(_ v: UInt16) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        appendLE32(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        appendLE32(16)
        appendLE16(1)                       // PCM
        appendLE16(1)                       // mono
        appendLE32(UInt32(sampleRate))
        appendLE32(UInt32(sampleRate) * 2)  // byte rate
        appendLE16(2)                       // block align
        appendLE16(16)                      // bits
        data.append(contentsOf: Array("data".utf8))
        appendLE32(UInt32(byteCount))
        for i in 0..<frames {
            let t = Double(i) / sampleRate
            let freq = t < 0.45 ? 880.0 : 1174.66
            let envelope = min(1.0, min(t, duration - t) * 20.0)
            let sample = sin(2 * .pi * freq * t) * 0.6 * envelope
            appendLE16(UInt16(bitPattern: Int16(sample * 32767)))
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.duckOthers])
            try session.setActive(true)
            audioPlayer = try AVAudioPlayer(data: data)
            // Loop in the foreground until mute / back-on-trail / stop
            // (about 10 s, near Android's 15 s window). Screen-off,
            // the notification sound is the reliable path.
            audioPlayer?.numberOfLoops = 10
            audioPlayer?.play()
        } catch {
            // Notification sound remains the fallback.
        }
    }

    private func stopAlertTone() {
        audioPlayer?.stop()
        audioPlayer = nil
    }

    func showBanner(_ message: String) {
        bannerMessage = message
        bannerTask?.cancel()
        bannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.bannerMessage = nil
        }
    }
}

// MARK: - Core Location delegate

extension AppModel: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.authorizationStatus = status
            if self.pendingStart {
                switch status {
                case .authorizedWhenInUse:
                    // Upgrade request for background alerts; start now
                    // so the user is never stuck waiting for iOS.
                    self.locationManager.requestAlwaysAuthorization()
                    self.beginMonitoring()
                case .authorizedAlways:
                    self.beginMonitoring()
                case .denied, .restricted:
                    self.pendingStart = false
                    self.showBanner(L10n.locationDenied + " — " + L10n.openIOSSettings)
                default:
                    break
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager,
                                     didUpdateLocations locations: [CLLocation]) {
        let fixes = locations.map { location in
            RawFix(lat: location.coordinate.latitude,
                   lon: location.coordinate.longitude,
                   accuracyM: location.horizontalAccuracy,
                   time: location.timestamp,
                   courseDeg: location.course,
                   speedMps: location.speed,
                   altitudeM: location.verticalAccuracy >= 0
                       ? location.altitude : nil)
        }
        Task { @MainActor [weak self] in
            guard let self, self.monitoring else { return }
            for fix in fixes {
                self.processRawFix(fix)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager,
                                     didUpdateHeading newHeading: CLHeading) {
        let heading = newHeading.trueHeading >= 0
            ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor [weak self] in
            guard let self, self.monitoring, heading >= 0 else { return }
            self.headingDeg = heading
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager,
                                     didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.monitoring else { return }
            let age = self.lastAcceptedAt.map {
                Date().timeIntervalSince($0)
            }
            if !self.hasFix || (age ?? .greatestFiniteMagnitude) > 45 {
                self.gpsSearching = true
            }
        }
    }
}

// MARK: - Notification delegate (foreground: in-app banner + tone)

extension AppModel: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler:
            @escaping (UNNotificationPresentationOptions) -> Void) {
        // The app is in the foreground: banner, haptics and tone are
        // already handled in-app, so suppress the system banner.
        completionHandler([])
    }
}
