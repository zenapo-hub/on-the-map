import Foundation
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
    private static let maxSpeedMps = ActivityDefaults.gpsBaseSpeedMps
    private static let baseAllowanceM = 60.0
    private static let accCapM = 50.0
    private static let confirmFixes = 3
    private static let pendingMaxAgeSec = 180.0

    private var lastAccepted: RawFix?
    private var pending: [RawFix] = []
    private var lastSeen: Date = .distantPast
    private var acceptedSpeedMps = GpsFilter.maxSpeedMps
    private(set) var lastDecision = ""

    mutating func reset() {
        lastAccepted = nil
        pending = []
        lastSeen = .distantPast
        acceptedSpeedMps = Self.maxSpeedMps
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
        var speed = Self.maxSpeedMps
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
                Self.plausible(lastPending, f, speedMps: Self.maxSpeedMps)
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
    @Published private(set) var trail: BuiltinTrail
    @Published private(set) var geometry: TrailGeometry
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
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 3
        locationManager.headingFilter = 5
        locationManager.activityType = .fitness
        locationManager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = locationManager.authorizationStatus
        UNUserNotificationCenter.current().delegate = self
        loadTrailState()
        refreshNotificationAuthorization()
    }

    // MARK: Trail + route state

    private func loadTrailState() {
        let saved = trailStates[trail.id] ?? TrailSavedState()
        routePoints = saved.routePoints
        thresholdM = saved.thresholdM ?? ActivityDefaults.defaultThresholdM
        recomputeRoute()
        if !monitoring {
            snapshot = computedRoute.map { PaceEngine.staticSnapshot(route: $0) }
                ?? RouteSnapshot()
        }
    }

    private func saveTrailState() {
        var saved = trailStates[trail.id] ?? TrailSavedState()
        saved.routePoints = routePoints
        saved.hasStoredPoints = true
        saved.thresholdM = thresholdM == ActivityDefaults.defaultThresholdM
            ? nil : thresholdM
        trailStates[trail.id] = saved
        Persistence.saveTrailStates(trailStates)
    }

    private func recomputeRoute() {
        computedRoute = RouteComputer.compute(points: routePoints, geometry: geometry)
        if let route = computedRoute {
            routePoints = route.points
        }
    }

    func selectTrail(_ newTrail: BuiltinTrail) {
        if newTrail.id == trail.id { return }
        if monitoring {
            showBanner(L10n.stopMonitoringToChangeTrail)
            return
        }
        trail = newTrail
        geometry = TrailGeometry(trail: newTrail)
        settings.selectedTrailId = newTrail.id
        Persistence.saveSettings(settings)
        hasFix = false
        fixCoord = nil
        deviationM = .nan
        nearestCoord = nil
        status = .onTrail
        loadTrailState()
        fitTrailCounter += 1
    }

    func setThreshold(_ metres: Int) {
        thresholdM = metres
        saveTrailState()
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
            snapshot = computedRoute.map { PaceEngine.staticSnapshot(route: $0) }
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
            snapshot = computedRoute.map { PaceEngine.staticSnapshot(route: $0) }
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
        locationManager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }
        showBanner(L10n.monitoringStarted)
    }

    func stopMonitoring() {
        monitoring = false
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
        snapshot = computedRoute.map { PaceEngine.staticSnapshot(route: $0) }
            ?? RouteSnapshot()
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
        let nearest = geometry.nearest(to: fix.coord)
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
            let sig = PaceEngine.signature(trailId: trail.id, points: routePoints)
            snapshot = PaceEngine.onFix(route: route, signature: sig,
                                        session: &paceSession,
                                        lat: fix.lat, lon: fix.lon, now: fix.time)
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
        }
    }

    private func confirmBackOnTrail() {
        stopAlertTone()
        cancelRepeatNotification()
        showBanner(L10n.backOnTrail)
        postNotification(id: Self.backNotificationId,
                         title: L10n.backOnTrail,
                         body: trail.name(hebrew: L10n.isHebrew),
                         sound: false)
        if settings.vibrateOn {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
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
                   speedMps: location.speed)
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
