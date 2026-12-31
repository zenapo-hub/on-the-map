import Foundation

enum MapBaseMode: String, Codable, CaseIterable, Sendable {
    case regular
    case topo
    case satellite
}

/// Per-trail saved state: route points + manual threshold override.
/// Stored as one JSON dictionary in UserDefaults, keyed by trail id,
/// mirroring Android's per-trailKey storage.
struct TrailSavedState: Codable, Sendable {
    var routePoints: [RoutePoint] = []
    var thresholdM: Int? = nil
    /// True once points were stored (even if later cleared), so a
    /// deliberately cleared list is not re-seeded.
    var hasStoredPoints: Bool = false
    /// Per-trail line colour (Phase 2); nil = default orange.
    /// Optional so Phase 1 saved JSON still decodes.
    var colorHex: String? = nil
    // Phase 2b additions (optional, old JSON still decodes).
    var activityId: String? = nil
    /// True when thresholdM was picked by hand; it then wins over the
    /// activity default even when equal to it.
    var thresholdManual: Bool? = nil
    var calibration: TrailCalibration? = nil
}

struct AppSettings: Codable, Sendable {
    var selectedTrailId: String = "int"
    var baseMode: MapBaseMode = .regular
    var headingUp: Bool = false
    var soundOn: Bool = true
    var vibrateOn: Bool = true
    var repeatMinutes: Int = 2   // Android Prefs.repeatMin default; 0 = none
    // Phase 2a additions. Decoded with decodeIfPresent below so
    // Phase 1 saved settings (without these keys) survive upgrade.
    var showPlaces: Bool = true
    var showKeyPoints: Bool = true
    var recordTrack: Bool = true
    // Phase 2b: voice guidance (Android default off), voice language
    // (nil = follow UI language), turn vibration (Android default on).
    var voiceGuidance: Bool = false
    var voiceLanguage: String? = nil
    var turnVibrate: Bool = true

    init() {}

    private enum CodingKeys: String, CodingKey {
        case selectedTrailId, baseMode, headingUp, soundOn, vibrateOn
        case repeatMinutes, showPlaces, showKeyPoints, recordTrack
        case voiceGuidance, voiceLanguage, turnVibrate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectedTrailId = try c.decodeIfPresent(String.self,
            forKey: .selectedTrailId) ?? "int"
        baseMode = try c.decodeIfPresent(MapBaseMode.self,
            forKey: .baseMode) ?? .regular
        headingUp = try c.decodeIfPresent(Bool.self,
            forKey: .headingUp) ?? false
        soundOn = try c.decodeIfPresent(Bool.self, forKey: .soundOn) ?? true
        vibrateOn = try c.decodeIfPresent(Bool.self,
            forKey: .vibrateOn) ?? true
        repeatMinutes = try c.decodeIfPresent(Int.self,
            forKey: .repeatMinutes) ?? 2
        showPlaces = try c.decodeIfPresent(Bool.self,
            forKey: .showPlaces) ?? true
        showKeyPoints = try c.decodeIfPresent(Bool.self,
            forKey: .showKeyPoints) ?? true
        recordTrack = try c.decodeIfPresent(Bool.self,
            forKey: .recordTrack) ?? true
        voiceGuidance = try c.decodeIfPresent(Bool.self,
            forKey: .voiceGuidance) ?? false
        voiceLanguage = try c.decodeIfPresent(String.self,
            forKey: .voiceLanguage)
        turnVibrate = try c.decodeIfPresent(Bool.self,
            forKey: .turnVibrate) ?? true
    }
}

enum Persistence {
    private static let settingsKey = "onthemap.settings.v1"
    private static let trailsKey = "onthemap.trails.v1"
    private static let paceKey = "onthemap.paceSession.v1"

    static func loadSettings() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return AppSettings() }
        return decoded
    }

    static func saveSettings(_ settings: AppSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    static func loadTrailStates() -> [String: TrailSavedState] {
        guard let data = UserDefaults.standard.data(forKey: trailsKey),
              let decoded = try? JSONDecoder().decode(
                [String: TrailSavedState].self, from: data)
        else { return [:] }
        return decoded
    }

    static func saveTrailStates(_ states: [String: TrailSavedState]) {
        if let data = try? JSONEncoder().encode(states) {
            UserDefaults.standard.set(data, forKey: trailsKey)
        }
    }

    static func loadPaceSession() -> PaceSession {
        guard let data = UserDefaults.standard.data(forKey: paceKey),
              let decoded = try? JSONDecoder().decode(PaceSession.self, from: data)
        else { return PaceSession() }
        return decoded
    }

    static func savePaceSession(_ session: PaceSession) {
        if let data = try? JSONEncoder().encode(session) {
            UserDefaults.standard.set(data, forKey: paceKey)
        }
    }
}
