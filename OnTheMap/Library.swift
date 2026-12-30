import Foundation
import Combine
import CryptoKit

// MARK: - App storage layout (Phase 2a)
//
// Everything the user creates lives under Application Support, so it
// survives closing the app and installing a new version over it, and
// is included in the device backup. Deleting the app deletes it.
//
//   Application Support/OnTheMap/
//     library.json            [LibraryTrail] index (atomic writes,
//                             previous copy kept as library.json.bak)
//     trails/<id>.txt         geometry, "lat,lon" per line, blank
//                             line = new polyline (same format as
//                             the bundled trail assets)
//     trails/<id>_elev.txt    one elevation (metres) per geometry
//                             point, blank line = no elevation for
//                             that point, blank line between
//                             polylines; absent when no elevation
//                             is known at all
//     recordings.json         [RecordingMeta] index of finished
//                             recordings (see Recorder.swift)
//     recordings/<id>.csv     recorded fixes, appended live
//
// Built-in trails stay in the app bundle and are never copied here.
// Phase 1 UserDefaults state (onthemap.settings.v1 selectedTrailId,
// onthemap.trails.v1 per-trail route points/threshold keyed by trail
// id) is untouched: a library trail id is a plain string, so it works
// as selectedTrailId and as a trailStates key exactly like a
// built-in id ("int", "golan", ...).

enum AppStorage {
    static var root: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OnTheMap", isDirectory: true)
    }
    static var trailsDir: URL {
        root.appendingPathComponent("trails", isDirectory: true)
    }
    static var recordingsDir: URL {
        root.appendingPathComponent("recordings", isDirectory: true)
    }
    static var libraryFile: URL {
        root.appendingPathComponent("library.json")
    }
    static var recordingsIndexFile: URL {
        root.appendingPathComponent("recordings.json")
    }

    @discardableResult
    static func ensureDirectories() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: trailsDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                at: recordingsDir, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Trail colours (port of TrailColors.java)

/// One colour per trail, chosen in the library. Default is the
/// Android v1.x orange, so trails look unchanged until recoloured.
enum TrailColors {
    static let defaultHex = "#ef6c00"

    static let palette: [String] = [
        "#ef6c00", // orange (default)
        "#c62828", // red
        "#1565c0", // blue
        "#2e7d32", // green
        "#6a1b9a", // purple
        "#00838f", // teal
        "#ad1457", // pink
        "#4e342e", // brown
        "#283593", // indigo
        "#000000", // black
    ]

    /// Hebrew colour names, same order as palette (Android NAME_HE).
    static let namesHe: [String] = [
        "כתום", "אדום", "כחול", "ירוק", "סגול",
        "טורקיז", "ורוד", "חום", "אינדיגו", "שחור",
    ]

    static func isValid(_ hex: String) -> Bool {
        palette.contains { $0.caseInsensitiveCompare(hex) == .orderedSame }
    }

    /// The palette spelling of a colour, or the default when unknown.
    static func normalize(_ hex: String) -> String {
        palette.first { $0.caseInsensitiveCompare(hex) == .orderedSame }
            ?? defaultHex
    }
}

// MARK: - Library trail entry

enum LibraryTrailSource: String, Codable, Sendable {
    case gpx
    case recording
}

/// One user trail in the library (imported GPX or a saved recording).
/// Built-in trails are not library entries; they stay in
/// BuiltinTrail.all. The id is "gpx_<16 hex>" for every user trail,
/// including recording-derived ones, exactly as Android
/// TrailLibrary.addUserTrail derives it from the content hash:
/// importing the same geometry+elevation again reuses the same id,
/// so its route points, threshold and colour carry over instead of
/// duplicating the trail.
struct LibraryTrail: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var source: LibraryTrailSource
    var approxLengthKm: Double
    var pointCount: Int
    var colorHex: String
    var createdAt: Date
    /// File name under trails/, e.g. "gpx_0123456789abcdef.txt".
    var geometryFile: String
    /// File name under trails/, nil when no elevation is known.
    var elevationFile: String?
}

// MARK: - Library store

/// Owns the user-trail library: the library.json index plus one
/// geometry (and optional elevation) text file per trail.
///
/// @MainActor ObservableObject, like AppModel which owns it: the UI
/// binds to `trails` directly, and every operation is a small local
/// file write (a very large imported GPX writes a few MB of text on
/// the import tap, which is acceptable and keeps ordering trivially
/// correct). No network, no background queue, no locking needed.
@MainActor
final class LibraryStore: ObservableObject {
    /// User trails, newest first (Android list order for user trails;
    /// built-ins are listed separately by the UI).
    @Published private(set) var trails: [LibraryTrail] = []

    private let directory: URL

    /// directory defaults to Application Support/OnTheMap; injectable
    /// for previews/tests.
    init(directory: URL = AppStorage.root) {
        self.directory = directory
        load()
    }

    private var trailsDir: URL {
        directory.appendingPathComponent("trails", isDirectory: true)
    }
    private var indexFile: URL {
        directory.appendingPathComponent("library.json")
    }

    func trail(id: String) -> LibraryTrail? {
        trails.first { $0.id == id }
    }

    // MARK: Add / rename / recolour / delete

    /// Add a trail from parsed geometry, or reuse the existing entry
    /// when the same geometry+elevation is already in the library
    /// (Android addUserTrail: same content = same id; a non-empty
    /// new name renames it; colour/createdAt/source are kept).
    /// Polylines with fewer than 2 valid points are dropped;
    /// elevations are padded/truncated to the geometry shape.
    /// Returns nil when nothing usable remains or the files cannot
    /// be written. Does not select the trail: the caller decides
    /// (Android makes it active; AppModel owns selection here).
    @discardableResult
    func addTrail(name: String,
                  polylines: [[Coord]],
                  elevations: [[Double?]],
                  source: LibraryTrailSource,
                  fallbackName: String = "My trail") -> LibraryTrail? {
        let cleaned = Self.cleaned(polylines: polylines,
                                   elevations: elevations)
        guard !cleaned.polylines.isEmpty else { return nil }
        let geometryText = Self.geometryText(cleaned.polylines)
        let hasElevation = cleaned.elevations.contains {
            $0.contains { $0 != nil }
        }
        let elevationText = hasElevation
            ? Self.elevationText(cleaned.elevations) : ""
        let id = "gpx_" + Self.hash16(geometryText + elevationText)

        guard ensureTrailsDir() else { return nil }
        let geometryFile = id + ".txt"
        let elevationFile = hasElevation ? id + "_elev.txt" : nil
        do {
            try geometryText.write(
                to: trailsDir.appendingPathComponent(geometryFile),
                atomically: true, encoding: .utf8)
            if let elevationFile {
                try elevationText.write(
                    to: trailsDir.appendingPathComponent(elevationFile),
                    atomically: true, encoding: .utf8)
            } else {
                // Re-import without elevation replaces a previous
                // elevation file for the same geometry.
                try? FileManager.default.removeItem(
                    at: trailsDir.appendingPathComponent(id + "_elev.txt"))
            }
        } catch {
            return nil
        }

        if let index = trails.firstIndex(where: { $0.id == id }) {
            var existing = trails[index]
            if !name.trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty {
                existing.name = Self.cleanName(name, fallback: existing.name)
            }
            existing.approxLengthKm = Self.lengthKm(cleaned.polylines)
            existing.pointCount = cleaned.polylines.reduce(0) { $0 + $1.count }
            existing.geometryFile = geometryFile
            existing.elevationFile = elevationFile
            trails[index] = existing
            save()
            return existing
        }

        let entry = LibraryTrail(
            id: id,
            name: Self.cleanName(name, fallback: fallbackName),
            source: source,
            approxLengthKm: Self.lengthKm(cleaned.polylines),
            pointCount: cleaned.polylines.reduce(0) { $0 + $1.count },
            colorHex: TrailColors.defaultHex,
            createdAt: Date(),
            geometryFile: geometryFile,
            elevationFile: elevationFile)
        trails.insert(entry, at: 0)
        save()
        return entry
    }

    /// Rename; an empty/whitespace name keeps the old one (Android).
    @discardableResult
    func rename(id: String, name: String) -> Bool {
        guard let index = trails.firstIndex(where: { $0.id == id })
        else { return false }
        trails[index].name = Self.cleanName(name,
                                            fallback: trails[index].name)
        save()
        return true
    }

    @discardableResult
    func setColor(id: String, colorHex: String) -> Bool {
        guard let index = trails.firstIndex(where: { $0.id == id })
        else { return false }
        trails[index].colorHex = TrailColors.normalize(colorHex)
        save()
        return true
    }

    /// Delete the entry and its geometry/elevation files. Route
    /// points and threshold stored under this id in UserDefaults are
    /// deliberately left (Android does the same): re-importing the
    /// same GPX restores them. If the deleted trail was selected,
    /// the caller falls back to a built-in trail.
    @discardableResult
    func delete(id: String) -> Bool {
        guard let index = trails.firstIndex(where: { $0.id == id })
        else { return false }
        let entry = trails.remove(at: index)
        try? FileManager.default.removeItem(
            at: trailsDir.appendingPathComponent(entry.geometryFile))
        if let elevationFile = entry.elevationFile {
            try? FileManager.default.removeItem(
                at: trailsDir.appendingPathComponent(elevationFile))
        }
        save()
        return true
    }

    // MARK: Geometry loading

    /// Geometry + elevations for TrailGeometry(polylines:elevations:).
    /// Elevations always match the geometry shape (nil = unknown).
    /// Nil when the geometry file is missing or holds no polyline.
    func loadGeometry(for trail: LibraryTrail)
        -> (polylines: [[Coord]], elevations: [[Double?]])? {
        guard let text = try? String(
            contentsOf: trailsDir.appendingPathComponent(trail.geometryFile),
            encoding: .utf8) else { return nil }
        let polylines = Self.parseGeometryText(text)
        guard !polylines.isEmpty else { return nil }
        var elevations: [[Double?]] = polylines.map {
            [Double?](repeating: nil, count: $0.count)
        }
        if let elevationFile = trail.elevationFile,
           let elevText = try? String(
            contentsOf: trailsDir.appendingPathComponent(elevationFile),
            encoding: .utf8) {
            elevations = Self.parseElevationText(elevText,
                                                 shape: polylines)
        }
        return (polylines, elevations)
    }

    // MARK: Naming helpers (Android TrailLibrary)

    /// Collapse whitespace, cap at 60 characters, fall back when empty.
    nonisolated static func cleanName(_ name: String, fallback: String) -> String {
        let collapsed = name
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let capped = String(collapsed.prefix(60))
            .trimmingCharacters(in: .whitespaces)
        return capped.isEmpty ? fallback : capped
    }

    /// Name from a GPX file name: strip path + .gpx, tidy separators.
    nonisolated static func nameFromFileName(_ fileName: String) -> String? {
        var name = (fileName as NSString).lastPathComponent
        if name.lowercased().hasSuffix(".gpx") {
            name = String(name.dropLast(4))
        }
        name = name.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let cleaned = cleanName(name, fallback: "")
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: Length

    /// Sum of haversine legs inside each polyline (segments are
    /// never joined), as Android TrailLibrary.measure.
    nonisolated static func lengthKm(_ polylines: [[Coord]]) -> Double {
        var metres = 0.0
        for pts in polylines where pts.count >= 2 {
            for i in 1..<pts.count {
                metres += TrailMath.haversineM(pts[i - 1], pts[i])
            }
        }
        return metres / 1000.0
    }

    // MARK: Index load/save

    private func load() {
        guard let data = try? Data(contentsOf: indexFile) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([LibraryTrail].self,
                                                from: data) else {
            // Corrupt index: start empty rather than crash. The file
            // itself is left in place until the next mutation saves
            // (which first copies it to library.json.bak).
            return
        }
        trails = decoded.sorted { $0.createdAt > $1.createdAt }
    }

    private func save() {
        guard ensureTrailsDir() else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(trails) else { return }
        // Keep the previous index as a one-step backup, then replace
        // atomically so a crash mid-write cannot truncate it.
        let backup = directory.appendingPathComponent("library.json.bak")
        if FileManager.default.fileExists(atPath: indexFile.path) {
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.copyItem(at: indexFile, to: backup)
        }
        try? data.write(to: indexFile, options: .atomic)
    }

    private func ensureTrailsDir() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: trailsDir, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }

    // MARK: Canonical text form + hash

    /// Drop invalid points and polylines left with < 2 points;
    /// normalise elevations to the surviving geometry shape.
    private static func cleaned(polylines: [[Coord]],
                                elevations: [[Double?]])
        -> (polylines: [[Coord]], elevations: [[Double?]]) {
        var outLines: [[Coord]] = []
        var outElev: [[Double?]] = []
        for (index, pts) in polylines.enumerated() {
            var line: [Coord] = []
            var elev: [Double?] = []
            for (pointIndex, point) in pts.enumerated() {
                guard point.lat.isFinite, point.lon.isFinite,
                      abs(point.lat) <= 90, abs(point.lon) <= 180
                else { continue }
                line.append(point)
                var value: Double? = nil
                if index < elevations.count,
                   pointIndex < elevations[index].count,
                   let candidate = elevations[index][pointIndex],
                   candidate.isFinite {
                    value = candidate
                }
                elev.append(value)
            }
            if line.count >= 2 {
                outLines.append(line)
                outElev.append(elev)
            }
        }
        return (outLines, outElev)
    }

    private static func geometryText(_ polylines: [[Coord]]) -> String {
        polylines.map { pts in
            pts.map { String(format: "%.7f,%.7f", $0.lat, $0.lon) }
                .joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    private static func elevationText(_ elevations: [[Double?]]) -> String {
        elevations.map { values in
            values.map { value in
                value.map { String(format: "%.1f", $0) } ?? ""
            }.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    /// First 16 hex chars of SHA-256, as Android sha256Hex(...).16.
    /// The hashed bytes are our canonical geometry+elevation text
    /// (Android hashes its single "lat,lon,ele" text; the id scheme
    /// and dedupe behaviour are the same, the exact hash of a given
    /// GPX differs between platforms).
    private static func hash16(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(8).map { String(format: "%02x", Int($0)) }.joined()
    }

    // MARK: Text parsing

    nonisolated static func parseGeometryText(_ text: String) -> [[Coord]] {
        var polylines: [[Coord]] = []
        var current: [Coord] = []
        func flush() {
            if current.count >= 2 { polylines.append(current) }
            current = []
        }
        for rawLine in text.split(separator: "\n",
                                  omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if line.isEmpty { flush(); continue }
            let parts = line.split(separator: ",")
            guard parts.count >= 2,
                  let lat = Double(parts[0].trimmingCharacters(
                    in: .whitespaces)),
                  let lon = Double(parts[1].trimmingCharacters(
                    in: .whitespaces)),
                  abs(lat) <= 90, abs(lon) <= 180 else { continue }
            current.append(Coord(lat: lat, lon: lon))
        }
        flush()
        return polylines
    }

    /// Positional parse against the geometry shape: one line per
    /// point (empty = unknown), one blank separator line between
    /// polylines. A short/truncated file pads with nil.
    nonisolated static func parseElevationText(_ text: String,
                                   shape: [[Coord]]) -> [[Double?]] {
        let lines = text.split(separator: "\n",
                               omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var cursor = 0
        var out: [[Double?]] = []
        for (segmentIndex, pts) in shape.enumerated() {
            if segmentIndex > 0 {
                // Skip the blank separator line when present.
                if cursor < lines.count, lines[cursor].isEmpty {
                    cursor += 1
                }
            }
            var values: [Double?] = []
            for _ in pts {
                if cursor < lines.count {
                    values.append(Double(lines[cursor]))
                    cursor += 1
                } else {
                    values.append(nil)
                }
            }
            out.append(values)
        }
        return out
    }
}
