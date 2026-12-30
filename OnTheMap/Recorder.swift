import Foundation

// MARK: - Track recording (port of TrackRecorder.java, Phase 2a subset)
//
// The recorder rides the fixes AppModel already receives while
// monitoring (no extra location requests). The caller feeds only
// GpsFilter-accepted fixes, exactly as Android MonitorService does,
// so the recorded line is clean of single-fix GPS spikes. Every kept
// fix is appended to recordings/<id>.csv immediately (unbuffered
// FileHandle write, like Android's flush per point), so a recording
// survives the app being killed: the file is simply there, and
// listRecordings() recovers it even when no index entry was written.
//
// Kept-fix rule (Android onFix): accuracy must be known and
// <= 100 m; the first fix is kept; then a fix is kept when it moved
// at least 3 m from the last kept one, or 30 s passed (stops stay
// visible, the line never goes silent while fixes exist).
//
// A GPS gap breaks the line instead of drawing a fake straight jump
// (Android isGap): silence over 120 s while moving over 50 m, or a
// jump no hiker could make in the elapsed time. Recorded distance
// never includes the jump across a gap, and GPX export starts a new
// trkseg there. No points are invented.
//
// Simplifications vs Android v2.17, deliberate for Phase 2a:
//   * no read-time smoothing / corner anchoring / small-jump
//     dropping: the stored fixes are shown and measured as recorded
//     (distance can read a little high under urban GPS jitter);
//   * no automatic resume of a recording restarted within
//     30 minutes: start/stop are explicit here, and an interrupted
//     recording is recovered as its own entry in the list instead
//     of being glued onto the next one.
// Raw fixes stay in the CSV untouched either way, so smoothing can
// be added on read later without losing data.

struct RecordedFix: Sendable, Hashable {
    var time: Date
    var lat: Double
    var lon: Double
    var ele: Double? = nil
    var accuracyM: Double
    var speedMps: Double? = nil
    var coord: Coord { Coord(lat: lat, lon: lon) }

    /// From a monitoring fix; ele comes from CLLocation.altitude
    /// (RawFix does not carry it). RawFix speed -1 means unknown.
    init(rawFix: RawFix, ele: Double?) {
        time = rawFix.time
        lat = rawFix.lat
        lon = rawFix.lon
        self.ele = ele
        accuracyM = rawFix.accuracyM
        speedMps = rawFix.speedMps >= 0 ? rawFix.speedMps : nil
    }

    init(time: Date, lat: Double, lon: Double, ele: Double? = nil,
         accuracyM: Double, speedMps: Double? = nil) {
        self.time = time
        self.lat = lat
        self.lon = lon
        self.ele = ele
        self.accuracyM = accuracyM
        self.speedMps = speedMps
    }
}

/// One finished (or recovered) recording. The index of these lives
/// in recordings.json; the fixes themselves live in the CSV file.
struct RecordingMeta: Identifiable, Codable, Hashable, Sendable {
    /// "rec_<start epoch ms>", also the CSV base name.
    var id: String
    var startedAt: Date
    var endedAt: Date
    /// Gap-aware recorded distance, metres.
    var distanceM: Double
    var pointCount: Int
    /// Trail that was active while recording, nil for a standalone
    /// (record-a-new-trail) recording or a recovered orphan whose
    /// index entry was never written.
    var trailId: String? = nil
    /// File name under recordings/, e.g. "rec_1767225600000.csv".
    var fileName: String
    var durationSec: Double { endedAt.timeIntervalSince(startedAt) }
}

/// Live recorder plus stored-recording access. @MainActor, like
/// AppModel which owns it and feeds it fixes; file appends are a
/// few dozen bytes per kept fix. Not an ObservableObject: AppModel
/// already publishes per-fix state, and reads pointCount/distanceM
/// from here when it does.
@MainActor
final class TrackRecorder {
    /// No good fix for this long while moving = a GPS gap. Normal
    /// recording keeps a point at least every 30 s even stationary,
    /// so 120 s of silence is a real outage, not a stop.
    nonisolated static let gapTimeSec = 120.0
    /// A time gap only breaks the line if he actually moved.
    nonisolated static let gapMinMoveM = 50.0
    /// Keep a fix at least this far from the last kept one...
    nonisolated static let minMoveM = 3.0
    /// ...or when this long passed since the last kept one.
    nonisolated static let keepEverySec = 30.0
    /// Fixes worse than this (or unknown accuracy) are never kept.
    /// Matches GpsFilter.maxAccuracyM.
    nonisolated static let maxAccuracyM = 100.0

    private(set) var isRecording = false
    private(set) var startedAt: Date? = nil
    private(set) var trailId: String? = nil
    /// Kept fixes of the live recording, oldest first.
    private(set) var fixes: [RecordedFix] = []
    /// Live gap-aware distance, metres.
    private(set) var distanceM = 0.0
    var pointCount: Int { fixes.count }

    private let directory: URL
    private var handle: FileHandle? = nil
    private var activeId: String? = nil
    private var activeFileName: String? = nil

    /// directory defaults to Application Support/OnTheMap;
    /// injectable for previews/tests. Must match LibraryStore's.
    init(directory: URL = AppStorage.root) {
        self.directory = directory
    }

    private var recordingsDir: URL {
        directory.appendingPathComponent("recordings", isDirectory: true)
    }
    private var indexFile: URL {
        directory.appendingPathComponent("recordings.json")
    }

    // MARK: Live recording

    /// Start a fresh recording. False when already recording or the
    /// CSV file cannot be created. trailId is remembered in the
    /// metadata (nil = standalone / record-a-new-trail).
    @discardableResult
    func start(trailId: String?, now: Date = Date()) -> Bool {
        guard !isRecording else { return false }
        do {
            try FileManager.default.createDirectory(
                at: recordingsDir, withIntermediateDirectories: true)
        } catch {
            return false
        }
        var stamp = Int64(now.timeIntervalSince1970 * 1000)
        var id = "rec_\(stamp)"
        var fileName = id + ".csv"
        while FileManager.default.fileExists(
            atPath: recordingsDir.appendingPathComponent(fileName).path) {
            stamp += 1
            id = "rec_\(stamp)"
            fileName = id + ".csv"
        }
        let url = recordingsDir.appendingPathComponent(fileName)
        guard FileManager.default.createFile(atPath: url.path,
                                             contents: nil),
              let fileHandle = try? FileHandle(forWritingTo: url)
        else { return false }
        handle = fileHandle
        activeId = id
        activeFileName = fileName
        self.trailId = trailId
        startedAt = now
        fixes = []
        distanceM = 0
        isRecording = true
        return true
    }

    /// Offer one GpsFilter-accepted fix. Returns true when kept
    /// (and already appended to the CSV on disk).
    @discardableResult
    func onFix(_ fix: RecordedFix) -> Bool {
        guard isRecording, let handle else { return false }
        guard fix.accuracyM > 0, fix.accuracyM <= Self.maxAccuracyM,
              fix.lat.isFinite, fix.lon.isFinite,
              abs(fix.lat) <= 90, abs(fix.lon) <= 180 else { return false }
        if let last = fixes.last {
            let dt = fix.time.timeIntervalSince(last.time)
            if dt < 0 { return false }
            let moved = TrailMath.haversineM(last.coord, fix.coord)
            if moved < Self.minMoveM, dt < Self.keepEverySec {
                return false
            }
            if !Self.isGap(last, fix) {
                distanceM += moved
            }
        }
        // CSV columns: lat,lon,ele,timeMs,acc,speed (ele/speed empty
        // when unknown). Android writes the first five identically;
        // the speed column is an iOS addition other readers ignore.
        let line = String(
            format: "%.7f,%.7f,%@,%lld,%.1f,%@\n",
            fix.lat, fix.lon,
            fix.ele.map { String(format: "%.1f", $0) } ?? "",
            Int64(fix.time.timeIntervalSince1970 * 1000),
            fix.accuracyM,
            fix.speedMps.map { String(format: "%.2f", $0) } ?? "")
        do {
            try handle.write(contentsOf: Data(line.utf8))
        } catch {
            return false
        }
        fixes.append(fix)
        return true
    }

    /// Stop and keep the recording. Returns its metadata, or nil
    /// when discarded as too short: fewer than 2 kept points (the
    /// only hard threshold Android applies, for save-as-trail; its
    /// list simply skips empty files). A discarded recording's CSV
    /// is deleted. Not recording also returns nil.
    @discardableResult
    func stop() -> RecordingMeta? {
        guard isRecording else { return nil }
        closeHandle()
        let meta: RecordingMeta?
        if fixes.count >= 2, let activeId, let activeFileName,
           let startedAt, let last = fixes.last {
            meta = RecordingMeta(
                id: activeId,
                startedAt: fixes.first?.time ?? startedAt,
                endedAt: last.time,
                distanceM: distanceM,
                pointCount: fixes.count,
                trailId: trailId,
                fileName: activeFileName)
            if let meta { upsertIndex(meta) }
        } else {
            meta = nil
            if let activeFileName {
                try? FileManager.default.removeItem(
                    at: recordingsDir.appendingPathComponent(activeFileName))
            }
        }
        resetLiveState()
        return meta
    }

    /// Stop and throw the recording away (file deleted, no index
    /// entry). Android discardRecordNewTrail.
    func discard() {
        guard isRecording else { return }
        closeHandle()
        if let activeFileName {
            try? FileManager.default.removeItem(
                at: recordingsDir.appendingPathComponent(activeFileName))
        }
        resetLiveState()
    }

    private func closeHandle() {
        try? handle?.close()
        handle = nil
    }

    private func resetLiveState() {
        isRecording = false
        startedAt = nil
        trailId = nil
        fixes = []
        distanceM = 0
        activeId = nil
        activeFileName = nil
    }

    // MARK: Stored recordings

    /// All recordings, newest first: index entries whose file still
    /// exists, plus orphan CSVs with no index entry (app killed
    /// mid-recording; metadata computed from the file, trailId nil).
    /// The live recording, if any, is included as an orphan-shaped
    /// entry once it holds a point, so the list can show it.
    func listRecordings() -> [RecordingMeta] {
        var byFileName: [String: RecordingMeta] = [:]
        for meta in loadIndex() {
            let url = recordingsDir.appendingPathComponent(meta.fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                byFileName[meta.fileName] = meta
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(
            atPath: recordingsDir.path)) ?? []
        for fileName in files where fileName.hasSuffix(".csv") {
            if byFileName[fileName] != nil { continue }
            let fixes = loadFixes(fileName: fileName)
            guard let first = fixes.first, let last = fixes.last
            else { continue }
            byFileName[fileName] = RecordingMeta(
                id: String(fileName.dropLast(4)),
                startedAt: first.time,
                endedAt: last.time,
                distanceM: Self.distanceM(fixes),
                pointCount: fixes.count,
                trailId: nil,
                fileName: fileName)
        }
        return byFileName.values.sorted { $0.startedAt > $1.startedAt }
    }

    /// Fixes of a stored recording, oldest first; bad lines skipped.
    func loadFixes(_ meta: RecordingMeta) -> [RecordedFix] {
        loadFixes(fileName: meta.fileName)
    }

    private func loadFixes(fileName: String) -> [RecordedFix] {
        let url = recordingsDir.appendingPathComponent(fileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return Self.parseCsv(text)
    }

    nonisolated static func parseCsv(_ text: String) -> [RecordedFix] {
        var out: [RecordedFix] = []
        for rawLine in text.split(separator: "\n") {
            let parts = rawLine.split(separator: ",",
                                      omittingEmptySubsequences: false)
            guard parts.count >= 4,
                  let lat = Double(parts[0]),
                  let lon = Double(parts[1]),
                  let timeMs = Int64(parts[3]) else { continue }
            let ele = parts[2].isEmpty ? nil : Double(parts[2])
            let accuracy = parts.count > 4 ? Double(parts[4]) ?? -1 : -1
            let speed = parts.count > 5 && !parts[5].isEmpty
                ? Double(parts[5]) : nil
            out.append(RecordedFix(
                time: Date(timeIntervalSince1970: Double(timeMs) / 1000),
                lat: lat, lon: lon, ele: ele,
                accuracyM: accuracy, speedMps: speed))
        }
        return out
    }

    /// Delete a stored recording (file + index entry). Refuses the
    /// live recording; discard() is the way to throw that away.
    @discardableResult
    func delete(_ meta: RecordingMeta) -> Bool {
        if isRecording, meta.fileName == activeFileName { return false }
        try? FileManager.default.removeItem(
            at: recordingsDir.appendingPathComponent(meta.fileName))
        var index = loadIndex()
        index.removeAll { $0.fileName == meta.fileName }
        saveIndex(index)
        return true
    }

    // MARK: Segments, distance, conversion

    /// Is there a GPS gap between two consecutive kept fixes?
    /// Either a long silence while moving, or a jump no hiker could
    /// make in the elapsed time (Android TrackRecorder.isGap).
    nonisolated static func isGap(_ a: RecordedFix, _ b: RecordedFix) -> Bool {
        let moved = TrailMath.haversineM(a.coord, b.coord)
        let dtSec = b.time.timeIntervalSince(a.time)
        if dtSec > gapTimeSec, moved > gapMinMoveM { return true }
        let allowed = 60 + 5 * max(0, dtSec)
            + min(max(a.accuracyM, 0), GpsFilter.goodAccuracyM)
            + min(max(b.accuracyM, 0), GpsFilter.goodAccuracyM)
        return moved > 150 && moved > allowed
    }

    /// Fixes split at GPS gaps. Single-point segments are kept
    /// (they are real recorded points; map/GPX callers may drop
    /// them, trail conversion does).
    nonisolated static func segments(_ fixes: [RecordedFix]) -> [[RecordedFix]] {
        var out: [[RecordedFix]] = []
        for fix in fixes {
            if let last = out.last?.last, !isGap(last, fix) {
                out[out.count - 1].append(fix)
            } else {
                out.append([fix])
            }
        }
        return out
    }

    /// Map-line coordinates per continuous segment.
    nonisolated static func segmentCoords(_ fixes: [RecordedFix]) -> [[Coord]] {
        segments(fixes).map { $0.map { $0.coord } }
    }

    /// Recorded distance: within continuous segments only, the jump
    /// across a GPS gap is never counted.
    nonisolated static func distanceM(_ fixes: [RecordedFix]) -> Double {
        var total = 0.0
        for segment in segments(fixes) where segment.count >= 2 {
            for i in 1..<segment.count {
                total += TrailMath.haversineM(segment[i - 1].coord,
                                              segment[i].coord)
            }
        }
        return total
    }

    /// Geometry + elevations for LibraryStore.addTrail(source:
    /// .recording): gap-split segments of 2+ points.
    nonisolated static func polylinesAndElevations(_ fixes: [RecordedFix])
        -> (polylines: [[Coord]], elevations: [[Double?]]) {
        let usable = segments(fixes).filter { $0.count >= 2 }
        return (usable.map { $0.map { $0.coord } },
                usable.map { $0.map { $0.ele } })
    }

    /// GPX 1.1 string for a stored recording (share/export).
    func gpxString(name: String, for meta: RecordingMeta) -> String {
        Gpx.exportRecording(name: name,
                            segments: Self.segments(loadFixes(meta)))
    }

    /// Suggested GPX file name, Android TrackRecorder.gpxName.
    nonisolated static func gpxFileName(startedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return "anachnu-al-hamapa-\(formatter.string(from: startedAt)).gpx"
    }

    // MARK: Index load/save

    private func loadIndex() -> [RecordingMeta] {
        guard let data = try? Data(contentsOf: indexFile) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([RecordingMeta].self, from: data)) ?? []
    }

    private func saveIndex(_ index: [RecordingMeta]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(index) else { return }
        try? data.write(to: indexFile, options: .atomic)
    }

    private func upsertIndex(_ meta: RecordingMeta) {
        var index = loadIndex()
        index.removeAll { $0.fileName == meta.fileName }
        index.append(meta)
        saveIndex(index)
    }
}
