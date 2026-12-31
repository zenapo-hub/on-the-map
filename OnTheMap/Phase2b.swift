import Foundation
import AVFoundation
import UIKit

// MARK: - Activity profiles (port of Android ActivityProfile.java v2.0)
//
// Per trail: walking / running / cycling. Sets the default deviation
// threshold and the pace band used for ETA sanity. A threshold picked
// by hand is stored separately (TrailSavedState.thresholdManual) and
// always wins over the activity default, so existing settings survive.

struct ActivityProfile: Identifiable, Sendable {
    let id: String
    let labelHe: String
    let labelEn: String
    let defaultThresholdM: Int
    let expectedPaceKmh: Double
    let minPaceKmh: Double
    let maxPaceKmh: Double
    let minProgressForPaceM: Double
    let minElapsedForPaceSec: Double
    let maxProgressSpeedMps: Double
    let gpsBaseSpeedMps: Double
    var label: String { L10n.isHebrew ? labelHe : labelEn }
    func paceSane(_ paceKmh: Double) -> Bool {
        paceKmh >= minPaceKmh && paceKmh <= maxPaceKmh
    }

    // Walking keeps the exact v1.x numbers.
    static let walking = ActivityProfile(
        id: "walk", labelHe: "הליכה", labelEn: "Walking",
        defaultThresholdM: 50, expectedPaceKmh: 4.0,
        minPaceKmh: 1.2, maxPaceKmh: 8.0, minProgressForPaceM: 500,
        minElapsedForPaceSec: 600, maxProgressSpeedMps: 3.5,
        gpsBaseSpeedMps: 5.0)
    static let running = ActivityProfile(
        id: "run", labelHe: "ריצה", labelEn: "Running",
        defaultThresholdM: 75, expectedPaceKmh: 9.0,
        minPaceKmh: 4.0, maxPaceKmh: 18.0, minProgressForPaceM: 800,
        minElapsedForPaceSec: 300, maxProgressSpeedMps: 7.0,
        gpsBaseSpeedMps: 8.0)
    static let cycling = ActivityProfile(
        id: "bike", labelHe: "אופניים", labelEn: "Cycling",
        defaultThresholdM: 100, expectedPaceKmh: 16.0,
        minPaceKmh: 5.0, maxPaceKmh: 40.0, minProgressForPaceM: 1500,
        minElapsedForPaceSec: 300, maxProgressSpeedMps: 15.0,
        gpsBaseSpeedMps: 16.0)
    static let all: [ActivityProfile] = [walking, running, cycling]
    static func of(_ id: String?) -> ActivityProfile {
        all.first(where: { $0.id == id }) ?? walking
    }
}

// MARK: - "I am on the trail" calibration (port of TrailCalibration.java)
//
// Stores the vector from the mapped nearest point to the user at
// calibration time and shifts the effective trail line by that vector
// nearby. Safety bounds (Android): offset capped at 75 m; full weight
// within 300 m and 30 min; cosine decay to zero at 1,500 m or 3 hours;
// tied to one trail; user can cancel any time.

struct TrailCalibration: Codable, Sendable {
    static let maxOffsetM = 75.0
    static let fullRadiusM = 300.0
    static let zeroRadiusM = 1500.0
    static let fullAgeSec = 30.0 * 60.0
    static let zeroAgeSec = 3.0 * 60.0 * 60.0

    var trailId: String
    var anchorLat: Double
    var anchorLon: Double
    var offsetEastM: Double
    var offsetNorthM: Double
    var createdAt: Date
    var rawDeviationM: Double

    var offsetM: Double { hypot(offsetEastM, offsetNorthM) }
    var anchor: Coord { Coord(lat: anchorLat, lon: anchorLon) }

    static func fromFix(trailId: String, fix: Coord, nearest: Coord,
                        now: Date) -> TrailCalibration {
        let east = (fix.lon - nearest.lon) * .pi / 180.0
            * TrailMath.earthR
            * cos((fix.lat + nearest.lat) / 2.0 * .pi / 180.0)
        let north = (fix.lat - nearest.lat) * .pi / 180.0 * TrailMath.earthR
        return TrailCalibration(
            trailId: trailId, anchorLat: fix.lat, anchorLon: fix.lon,
            offsetEastM: east, offsetNorthM: north, createdAt: now,
            rawDeviationM: TrailMath.haversineM(fix, nearest))
    }

    private static func decay(_ value: Double, full: Double,
                              zero: Double) -> Double {
        if value <= full { return 1.0 }
        if value >= zero { return 0.0 }
        let f = (value - full) / (zero - full)
        return 0.5 * (1.0 + cos(.pi * f))
    }

    /// 1 = full correction here/now, 0 = no correction.
    func weight(at coord: Coord, now: Date) -> Double {
        let distM = TrailMath.haversineM(coord, anchor)
        let ageSec = max(0, now.timeIntervalSince(createdAt))
        return min(Self.decay(distM, full: Self.fullRadiusM,
                              zero: Self.zeroRadiusM),
                   Self.decay(ageSec, full: Self.fullAgeSec,
                              zero: Self.zeroAgeSec))
    }

    func expired(now: Date) -> Bool {
        now.timeIntervalSince(createdAt) >= Self.zeroAgeSec
    }

    /// Shift a raw nearest result by the weighted offset and recompute
    /// deviation/bearing. Returns (nearest, weight); weight 0 = unchanged.
    func apply(fix: Coord, nearest: Nearest, now: Date)
        -> (nearest: Nearest, weight: Double) {
        guard let point = nearest.point else { return (nearest, 0) }
        let w = weight(at: fix, now: now)
        if w <= 0 { return (nearest, 0) }
        let dLat = (offsetNorthM * w / TrailMath.earthR) * 180.0 / .pi
        let cosLat = cos(point.lat * .pi / 180.0)
        let dLon = abs(cosLat) < 1e-9 ? 0.0
            : (offsetEastM * w / (TrailMath.earthR * cosLat)) * 180.0 / .pi
        var shifted = nearest
        let shiftedPoint = Coord(lat: point.lat + dLat,
                                 lon: point.lon + dLon)
        shifted.point = shiftedPoint
        shifted.distanceM = TrailMath.haversineM(fix, shiftedPoint)
        shifted.bearingDeg = TrailMath.bearingDeg(from: fix, to: shiftedPoint)
        return (shifted, w)
    }
}

// MARK: - Turn guidance (port of TurnEngine.java v1.37)
//
// A turn is a significant heading change over a ±30 m window around a
// route-path vertex; candidates within 75 m merge into the strongest;
// turns within 50 m of the route ends are ignored.

struct TrailTurn: Identifiable, Sendable {
    var id: Double { progressM }
    var progressM: Double
    var direction: Int          // +1 right, -1 left
    var angleDeg: Double        // signed, + = right
    var bearingOutDeg: Double
    var isFork: Bool { abs(angleDeg) >= 35.0 && abs(angleDeg) <= 120.0 }
}

enum TurnEngine {
    static let minAngleDeg = 35.0
    static let windowM = 30.0
    static let mergeM = 75.0
    static let endGuardM = 50.0
    static let alertDistanceM = 35.0
    static let showDistanceM = 120.0

    static func turns(coords: [Coord], cumM: [Double]) -> [TrailTurn] {
        var out: [TrailTurn] = []
        let n = min(coords.count, cumM.count)
        guard n >= 3 else { return out }
        let total = cumM[n - 1]
        for i in 1..<(n - 1) {
            let p = cumM[i]
            if p < endGuardM || p > total - endGuardM { continue }
            let before = pointAt(coords: coords, cumM: cumM, n: n,
                                 distance: p - windowM)
            let after = pointAt(coords: coords, cumM: cumM, n: n,
                                distance: p + windowM)
            let bIn = TrailMath.bearingDeg(from: before, to: coords[i])
            let bOut = TrailMath.bearingDeg(from: coords[i], to: after)
            let delta = TrailMath.relativeBearingDeg(bearing: bOut,
                                                     heading: bIn)
            if abs(delta) < minAngleDeg { continue }
            let candidate = TrailTurn(progressM: p,
                                      direction: delta > 0 ? 1 : -1,
                                      angleDeg: delta, bearingOutDeg: bOut)
            if let last = out.last, p - last.progressM < mergeM {
                if abs(delta) > abs(last.angleDeg) {
                    out[out.count - 1] = candidate
                }
                continue
            }
            out.append(candidate)
        }
        return out
    }

    private static func pointAt(coords: [Coord], cumM: [Double], n: Int,
                                distance d: Double) -> Coord {
        if d <= cumM[0] { return coords[0] }
        if d >= cumM[n - 1] { return coords[n - 1] }
        var lo = 0, hi = n - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if cumM[mid] <= d { lo = mid } else { hi = mid - 1 }
        }
        let seg = cumM[lo + 1] - cumM[lo]
        let f = seg > 0 ? (d - cumM[lo]) / seg : 0
        return Coord(lat: coords[lo].lat
                        + (coords[lo + 1].lat - coords[lo].lat) * f,
                     lon: coords[lo].lon
                        + (coords[lo + 1].lon - coords[lo].lon) * f)
    }

    /// Next turn still ahead (passed once progress is 10 m beyond it).
    static func nextTurn(_ turns: [TrailTurn],
                         progressM: Double) -> TrailTurn? {
        turns.first(where: { $0.progressM >= progressM - 10.0 })
    }
}

// MARK: - Voice guidance (AVSpeechSynthesizer, Android VoiceGuide v2.11)
//
// A language is spoken only when a real voice for it is installed;
// otherwise nothing is spoken in a wrong accent. Voice language is
// chosen in the app (Hebrew/English), independent of the UI language.

@MainActor
final class VoiceGuide: NSObject, ObservableObject {
    static let shared = VoiceGuide()
    private let synthesizer = AVSpeechSynthesizer()
    @Published private(set) var speaking = false

    override private init() {
        super.init()
        synthesizer.delegate = self
    }

    static func voiceInstalled(language: String) -> Bool {
        AVSpeechSynthesisVoice.speechVoices().contains {
            $0.language.hasPrefix(language)
        }
    }

    /// Returns false when no voice for the language is installed.
    @discardableResult
    func speak(_ text: String, language: String) -> Bool {
        guard Self.voiceInstalled(language: language) else {
            DiagLog.log("voice guide: no voice for \(language)")
            return false
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(
            language: language == "he" ? "he-IL" : "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        // Duck other audio briefly; never fight the alert tone.
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, options: [.duckOthers, .mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        synthesizer.speak(utterance)
        return true
    }

    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
    }

    // Guidance texts follow the voice language, not the UI language.
    static func turnText(direction: Int, distanceM: Double, fork: Bool,
                         hebrew: Bool) -> String {
        let d = Int(distanceM.rounded())
        if hebrew {
            if fork {
                return "במזלג בחר את הענף " + (direction > 0 ? "הימני" : "השמאלי")
            }
            return "בעוד \(d) מטר פנה " + (direction > 0 ? "ימינה" : "שמאלה")
        }
        if fork {
            return "At the fork, take the "
                + (direction > 0 ? "right" : "left") + " branch"
        }
        return "In \(d) meters, turn " + (direction > 0 ? "right" : "left")
    }

    static func deviationText(deviationM: Double, bearingDeg: Double,
                              hebrew: Bool) -> String {
        let d = Int(deviationM.rounded())
        let compassHe = ["צפון", "צפון מזרח", "מזרח", "דרום מזרח",
                         "דרום", "דרום מערב", "מערב", "צפון מערב"]
        let compassEn = ["north", "northeast", "east", "southeast",
                         "south", "southwest", "west", "northwest"]
        let normalized = ((bearingDeg.truncatingRemainder(dividingBy: 360))
            + 360).truncatingRemainder(dividingBy: 360)
        let i = Int((normalized / 45.0).rounded()) % 8
        if hebrew {
            return "סטית מהשביל. השביל \(d) מטר \(compassHe[i])"
        }
        return "You are off the trail. The trail is \(d) meters \(compassEn[i])"
    }

    static func simpleText(kind: String, hebrew: Bool) -> String {
        switch kind {
        case "back": return hebrew ? "חזרת לשביל" : "Back on the trail"
        case "keypoint":
            return hebrew ? "נקודת מפתח בעוד חמישים מטר"
                : "Key point in fifty meters"
        case "arrival": return hebrew ? "הגעת לסיום" : "You have arrived"
        default: return ""
        }
    }

    static func testScript(hebrew: Bool) -> String {
        hebrew
            ? "בעוד שלושים וחמישה מטר פנה ימינה. "
                + "בעוד שלושים וחמישה מטר פנה שמאלה. "
                + "במזלג בחר את הענף הימני. "
                + "במזלג בחר את הענף השמאלי. "
                + "סטית מהשביל. השביל שמונים מטר צפון מערב. "
                + "חזרת לשביל. נקודת מפתח בעוד חמישים מטר. הגעת לסיום."
            : "In thirty five meters, turn right. "
                + "In thirty five meters, turn left. "
                + "At the fork, take the right branch. "
                + "At the fork, take the left branch. "
                + "You are off the trail. The trail is eighty meters northwest. "
                + "Back on the trail. Key point in fifty meters. "
                + "You have arrived."
    }
}

extension VoiceGuide: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = true }
    }
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = false }
    }
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = false }
    }
}

// MARK: - Diagnostic log (port of DiagLog.java, capped ~64 KB)

enum DiagLog {
    private static let maxBytes = 64 * 1024
    private static let lock = NSLock()

    private static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory,
                                 in: .userDomainMask).first?
            .appendingPathComponent("diag.log")
    }

    static func log(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd.MM HH:mm:ss.SSS"
        let line = formatter.string(from: Date()) + "  " + message + "\n"
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
        if let size = (try? FileManager.default.attributesOfItem(
            atPath: url.path)[.size]) as? Int, size > maxBytes,
           let all = try? Data(contentsOf: url) {
            var start = all.count / 2
            while start < all.count && all[start] != 0x0A { start += 1 }
            if start < all.count { start += 1 }
            try? all.subdata(in: start..<all.count).write(to: url)
        }
    }

    static func readAll() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL,
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "" }
        return text
    }

    static func tail(lines: Int) -> String {
        let all = readAll().split(separator: "\n", omittingEmptySubsequences: false)
        return all.suffix(lines).joined(separator: "\n")
    }
}

// MARK: - Place search (Nominatim + local places, Android PlaceSearch)
//
// Nominatim usage policy: identifying User-Agent, caller debounces
// (search on submit / 700 ms pause, never per keystroke), max 8
// results, results cached in memory. The query text and a coarse
// ~1-degree viewbox around the map centre / current location are sent
// (bias only, bounded=0); no precise location leaves the phone.
// Android also merges the phone Geocoder; iOS has no keyless
// equivalent with Hebrew quality, so sources are Nominatim + the
// embedded places of the active trail (offline fuzzy match).

struct SearchResult: Identifiable, Sendable {
    var id: String { "\(lat),\(lon),\(name)" }
    var name: String
    var region: String
    var lat: Double
    var lon: Double
    var type: String
    var source: String   // nominatim / local / link
    var score: Double = 0
    var coord: Coord { Coord(lat: lat, lon: lon) }
}

enum PlaceSearch {
    static let userAgent = "AlHamapa/0.3.0 (iOS; On the Map; personal trail app)"

    static func search(query: String, bias: Coord?,
                       local: [TrailPlace]) async throws -> [SearchResult] {
        var all: [SearchResult] = []
        var failure: Error?
        do {
            all += try await nominatim(query: query, bias: bias)
        } catch {
            failure = error
        }
        all += localSearch(query: query, local: local)
        if all.isEmpty, let failure { throw failure }
        let q = normalize(query)
        for i in all.indices {
            if all[i].score == 0 {
                all[i].score = tokenScore(query: query, text: all[i].name)
            }
            if normalize(all[i].name) == q { all[i].score += 2 }
        }
        all.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if let bias {
                return TrailMath.haversineM(bias, a.coord)
                    < TrailMath.haversineM(bias, b.coord)
            }
            return false
        }
        var out: [SearchResult] = []
        for result in all {
            let dup = out.contains { kept in
                let d = TrailMath.haversineM(kept.coord, result.coord)
                return d < 120 || (d < 400
                    && normalize(kept.name) == normalize(result.name))
            }
            if !dup { out.append(result) }
            if out.count >= 10 { break }
        }
        return out
    }

    private static func nominatim(query: String,
                                  bias: Coord?) async throws -> [SearchResult] {
        var components = URLComponents(
            string: "https://nominatim.openstreetmap.org/search")!
        var items = [
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "addressdetails", value: "1"),
            URLQueryItem(name: "namedetails", value: "1"),
            URLQueryItem(name: "accept-language", value: "he,en"),
            URLQueryItem(name: "q", value: query),
        ]
        if let bias {
            // ~1 degree box; bounded=0 = prefer, not restrict.
            items.append(URLQueryItem(
                name: "viewbox",
                value: "\(bias.lon - 1.0),\(bias.lat + 1.0),"
                    + "\(bias.lon + 1.0),\(bias.lat - 1.0)"))
            items.append(URLQueryItem(name: "bounded", value: "0"))
        }
        components.queryItems = items
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        return parseNominatim(data: data, query: query)
    }

    /// Parse a Nominatim jsonv2 response; exact-name matches first.
    static func parseNominatim(data: Data, query: String) -> [SearchResult] {
        guard let array = (try? JSONSerialization.jsonObject(with: data))
                as? [[String: Any]] else { return [] }
        var out: [SearchResult] = []
        for object in array {
            guard let lat = doubleValue(object["lat"]),
                  let lon = doubleValue(object["lon"]) else { continue }
            let names = object["namedetails"] as? [String: Any]
            guard let name = firstNonEmpty(
                names?["name:he"] as? String,
                object["name"] as? String,
                names?["name:en"] as? String,
                names?["name"] as? String) else { continue }
            out.append(SearchResult(
                name: name, region: regionOf(object, name: name),
                lat: lat, lon: lon,
                type: object["type"] as? String ?? "",
                source: "nominatim"))
        }
        let q = normalize(query)
        out = out.enumerated().sorted { a, b in
            let ea = normalize(a.element.name) == q ? 0 : 1
            let eb = normalize(b.element.name) == q ? 0 : 1
            return ea != eb ? ea < eb : a.offset < b.offset
        }.map { $0.element }
        var deduped: [SearchResult] = []
        for result in out {
            let dup = deduped.contains {
                $0.name == result.name
                    && TrailMath.haversineM($0.coord, result.coord) < 200
            }
            if !dup { deduped.append(result) }
        }
        return deduped
    }

    private static func regionOf(_ object: [String: Any],
                                 name: String) -> String {
        guard let address = object["address"] as? [String: Any] else {
            return ""
        }
        let area = firstNonEmpty(address["state"] as? String,
                                 address["county"] as? String,
                                 address["state_district"] as? String,
                                 address["region"] as? String)
        let country = address["country"] as? String
        var parts: [String] = []
        if let area, area != name { parts.append(area) }
        if let country, !country.isEmpty, country != name {
            parts.append(country)
        }
        return parts.joined(separator: ", ")
    }

    /// Fuzzy word match over embedded trail places (offline).
    static func localSearch(query: String,
                            local: [TrailPlace]) -> [SearchResult] {
        let words = normalize(query).split(separator: " ")
        guard !words.isEmpty else { return [] }
        var out: [SearchResult] = []
        for place in local {
            let name = place.displayName(lang: "he")
            if name.isEmpty { continue }
            let hay = name + " " + (place.nameEn ?? "") + " "
                + (place.nameLocal ?? "") + " "
                + PlaceCategory.labelHe(place.category) + " "
                + PlaceCategory.labelEn(place.category)
            let score = tokenScore(query: query, text: hay)
            let matched = Int((score * Double(words.count)).rounded())
            if score < 0.5 || (words.count > 1 && matched < 2) { continue }
            out.append(SearchResult(
                name: name, region: PlaceCategory.labelHe(place.category),
                lat: place.coord.lat, lon: place.coord.lon,
                type: place.category, source: "local", score: score))
        }
        return out
    }

    /// Fraction of query words matched in text (Hebrew final letters
    /// normalised; prefix match either way, דרום ~ דרומי).
    static func tokenScore(query: String, text: String) -> Double {
        let words = normalize(query).split(separator: " ")
        let hay = normalize(text)
            .split(whereSeparator: { " ,·/-".contains($0) })
        var matched = 0, total = 0
        for word in words where !word.isEmpty {
            total += 1
            let wn = finalLetters(String(word))
            for h in hay where !h.isEmpty {
                let hn = finalLetters(String(h))
                if wn == hn
                    || (wn.count >= 3 && hn.hasPrefix(wn))
                    || (hn.count >= 3 && wn.hasPrefix(hn)) {
                    matched += 1
                    break
                }
            }
        }
        return total == 0 ? 0 : Double(matched) / Double(total)
    }

    private static func finalLetters(_ s: String) -> String {
        s.replacingOccurrences(of: "ם", with: "מ")
            .replacingOccurrences(of: "ן", with: "נ")
            .replacingOccurrences(of: "ף", with: "פ")
            .replacingOccurrences(of: "ץ", with: "צ")
            .replacingOccurrences(of: "ך", with: "כ")
    }

    static func normalize(_ s: String) -> String {
        let stripped = s.lowercased()
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "׳", with: "")
            .replacingOccurrences(of: "״", with: "")
            .replacingOccurrences(of: "`", with: "")
        return stripped.split(separator: " ").joined(separator: " ")
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let value, !value.trimmingCharacters(
                in: .whitespaces).isEmpty {
                return value.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }
}

// MARK: - Google / Waze links (Android GoogleLinks + RoutePoints)
//
// Paste coordinates, a Waze link or a Google Maps link (with share
// text around it) and get coordinates + name. Long links parse
// offline; short links resolve over the network at entry time only
// (the link itself is sent to Google/Waze to follow the redirect).
// Outbound: open a point in Google Maps / Waze / Street View.

enum MapLinks {
    struct Resolved: Sendable {
        var coord: Coord?
        var name: String?
    }

    static func googleMapsURL(coord: Coord, name: String?) -> URL? {
        var components = URLComponents(
            string: "https://www.google.com/maps/search/")!
        let query = (name?.isEmpty == false)
            ? name! : "\(coord.lat),\(coord.lon)"
        components.queryItems = [
            URLQueryItem(name: "api", value: "1"),
            URLQueryItem(name: "query", value: query),
        ]
        return components.url
    }

    static func wazeURL(coord: Coord) -> URL? {
        URL(string: "https://waze.com/ul?ll=\(coord.lat),\(coord.lon)"
            + "&navigate=yes")
    }

    /// Google Street View at the exact pinned point (Android v2.3).
    static func streetViewURL(coord: Coord) -> URL? {
        URL(string: "https://www.google.com/maps/@?api=1"
            + "&map_action=pano&viewpoint=\(coord.lat),\(coord.lon)")
    }

    // MARK: Parsing pasted text

    static func parseCoordinates(_ text: String) -> Coord? {
        guard let regex = try? NSRegularExpression(
            pattern: #"(-?\d{1,2}\.\d{3,})\s*,\s*(-?\d{1,3}\.\d{3,})"#)
        else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let latRange = Range(match.range(at: 1), in: text),
                  let lonRange = Range(match.range(at: 2), in: text),
                  let lat = Double(text[latRange]),
                  let lon = Double(text[lonRange]),
                  abs(lat) <= 90, abs(lon) <= 180,
                  !(lat == 0 && lon == 0) else { continue }
            return Coord(lat: lat, lon: lon)
        }
        return nil
    }

    private static func firstMatch(pattern: String, in text: String,
                                   group: Int = 0) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let matchRange = Range(match.range(at: group), in: text)
        else { return nil }
        return String(text[matchRange])
    }

    static func extractWazeURL(_ text: String) -> String? {
        guard var url = firstMatch(
            pattern: #"https?://(?:www\.|ul\.)?waze\.com/\S+"#, in: text)
        else { return nil }
        while let last = url.last, ".,;:!?)]}\"'".contains(last) {
            url.removeLast()
        }
        return url
    }

    static func extractGoogleURL(_ text: String) -> String? {
        guard var url = firstMatch(
            pattern: #"https?://(?:maps\.app\.goo\.gl|share\.google|goo\.gl/maps|maps\.google\.[a-z.]+|(?:www\.)?google\.[a-z.]+/maps)[^\s"'<>]*"#,
            in: text) else { return nil }
        while let last = url.last, ".,;:!?]}\"'".contains(last) {
            url.removeLast()
        }
        return isGoogleMapsURL(url) ? url : nil
    }

    static func isGoogleMapsURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString.trimmingCharacters(
                in: .whitespaces)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        let path = url.path
        if host == "maps.app.goo.gl" || host == "share.google" {
            return path.count > 1
        }
        if host == "goo.gl" { return path.hasPrefix("/maps") }
        func suffixOK(_ suffix: String) -> Bool {
            suffix.range(of: #"^[a-z]{2,3}(\.[a-z]{2})?$"#,
                         options: .regularExpression) != nil
        }
        if host.hasPrefix("maps.google.") {
            return suffixOK(String(host.dropFirst("maps.google.".count)))
        }
        var bare = host
        if bare.hasPrefix("www.") { bare = String(bare.dropFirst(4)) }
        if bare.hasPrefix("google.") {
            return suffixOK(String(bare.dropFirst("google.".count)))
                && (path == "/maps" || path.hasPrefix("/maps/"))
        }
        return false
    }

    /// Waze short link waze.com/ul/h<geohash> carries the destination
    /// as a geohash — decode locally, no internet (Android v2.15).
    static func decodeWazeGeohash(_ url: String) -> Coord? {
        guard var code = firstMatch(
            pattern: #"waze\.com/ul/([a-z0-9]+)"#, in: url, group: 1)?
            .lowercased() else { return nil }
        if code.count > 1, code.hasPrefix("h") { code.removeFirst() }
        guard code.count >= 6, code.count <= 12 else { return nil }
        let alphabet = Array("0123456789bcdefghjkmnpqrstuvwxyz")
        var latLo = -90.0, latHi = 90.0, lonLo = -180.0, lonHi = 180.0
        var even = true
        for char in code {
            guard let value = alphabet.firstIndex(of: char) else {
                return nil
            }
            for bit in stride(from: 4, through: 0, by: -1) {
                let set = (value >> bit) & 1 == 1
                if even {
                    let mid = (lonLo + lonHi) / 2
                    if set { lonLo = mid } else { lonHi = mid }
                } else {
                    let mid = (latLo + latHi) / 2
                    if set { latLo = mid } else { latHi = mid }
                }
                even.toggle()
            }
        }
        let coord = Coord(lat: (latLo + latHi) / 2,
                          lon: (lonLo + lonHi) / 2)
        return (coord.lat == 0 && coord.lon == 0) ? nil : coord
    }

    /// Parse a long Google Maps URL offline. Coordinate priority:
    /// !3d/!4d (the place) > q/ll/center/destination > @lat,lon
    /// (viewport centre).
    static func parseGoogleURL(_ urlString: String) -> Resolved? {
        let decoded = urlString.removingPercentEncoding ?? urlString
        var coord: Coord?
        if let latText = firstMatch(pattern: #"!3d(-?\d+\.\d+)"#,
                                    in: decoded, group: 1),
           let lonText = firstMatch(pattern: #"!4d(-?\d+\.\d+)"#,
                                    in: decoded, group: 1),
           let lat = Double(latText), let lon = Double(lonText),
           abs(lat) <= 90, abs(lon) <= 180 {
            coord = Coord(lat: lat, lon: lon)
        }
        var paramName: String?
        if let components = URLComponents(string: urlString) {
            for param in ["q", "query", "ll", "center", "destination",
                          "daddr"] {
                guard let value = components.queryItems?
                    .first(where: { $0.name == param })?.value
                else { continue }
                if let pair = parseCoordinates(value) {
                    if coord == nil { coord = pair }
                } else if paramName == nil {
                    paramName = cleanPlaceName(value)
                }
            }
        }
        if coord == nil,
           let latText = firstMatch(
               pattern: #"@(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)"#,
               in: decoded, group: 1),
           let lonText = firstMatch(
               pattern: #"@(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)"#,
               in: decoded, group: 2),
           let lat = Double(latText), let lon = Double(lonText),
           abs(lat) <= 90, abs(lon) <= 180 {
            coord = Coord(lat: lat, lon: lon)
        }
        var name: String?
        if let segment = firstMatch(
            pattern: #"/(?:place|search)/([^/@?#]+)"#,
            in: urlString, group: 1) {
            let decodedSegment = (segment.removingPercentEncoding
                ?? segment).replacingOccurrences(of: "+", with: " ")
            if parseCoordinates(decodedSegment) == nil {
                name = cleanPlaceName(decodedSegment)
            }
        }
        if name == nil { name = paramName }
        if coord == nil && name == nil { return nil }
        return Resolved(coord: coord, name: name)
    }

    private static func cleanPlaceName(_ raw: String) -> String? {
        let cleaned = raw.replacingOccurrences(of: "+", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Full pasted-text resolution: coordinates / Waze / Google,
    /// following short-link redirects when needed (network).
    static func resolve(text: String) async throws -> Resolved {
        if let waze = extractWazeURL(text) {
            if let coord = decodeWazeGeohash(waze) {
                return Resolved(coord: coord, name: shareName(text))
            }
            if waze.contains("ll"), let coord = parseCoordinates(
                waze.removingPercentEncoding ?? waze) {
                return Resolved(coord: coord, name: shareName(text))
            }
            let resolved = try await followRedirects(waze)
            if let coord = parseCoordinates(
                resolved.finalURL.removingPercentEncoding
                    ?? resolved.finalURL)
                ?? firstMatch(pattern: #"ll[.=](-?\d{1,2}\.\d+)\s*(?:,|%2C)\s*(-?\d{1,3}\.\d+)"#,
                              in: resolved.body)
                    .flatMap({ parseCoordinates($0) }) {
                return Resolved(coord: coord,
                                name: wazeTitleName(resolved.body)
                                    ?? shareName(text))
            }
            throw URLError(.cannotParseResponse)
        }
        if let google = extractGoogleURL(text) {
            if let parsed = parseGoogleURL(google), parsed.coord != nil {
                return Resolved(coord: parsed.coord,
                                name: parsed.name ?? shareName(text))
            }
            let resolved = try await followRedirects(google)
            if let parsed = parseGoogleURL(resolved.finalURL),
               parsed.coord != nil {
                return Resolved(coord: parsed.coord,
                                name: parsed.name ?? shareName(text))
            }
            if let coord = parseCoordinates(resolved.body) {
                return Resolved(coord: coord, name: shareName(text))
            }
            throw URLError(.cannotParseResponse)
        }
        if let coord = parseCoordinates(text) {
            return Resolved(coord: coord, name: shareName(text))
        }
        throw URLError(.cannotParseResponse)
    }

    private static func shareName(_ text: String) -> String? {
        for rawLine in text.split(separator: "\n") {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.contains("http") { continue }
            if line.lowercased().hasPrefix("check out ") {
                line = String(line.dropFirst("check out ".count))
            }
            if parseCoordinates(line) != nil { continue }
            if line.count <= 60 { return line }
        }
        return nil
    }

    private static func wazeTitleName(_ body: String) -> String? {
        guard let title = firstMatch(pattern: #"<title>(.*?)</title>"#,
                                     in: body, group: 1) else { return nil }
        var name = title
        if let range = name.range(of: "Driving directions to ",
                                  options: .caseInsensitive) {
            name = String(name[range.upperBound...])
        }
        if let range = name.range(of: " - Waze",
                                  options: [.caseInsensitive, .backwards]) {
            name = String(name[..<range.lowerBound])
        }
        // "דרך הכרמל, בית חנניה" -> "בית חנניה"; "6511, קיסריה" -> "קיסריה"
        if let comma = name.lastIndex(of: ",") {
            let tail = name[name.index(after: comma)...]
                .trimmingCharacters(in: .whitespaces)
            if !tail.isEmpty { name = tail }
        }
        let cleaned = name.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func followRedirects(_ urlString: String) async throws
        -> (finalURL: String, body: String) {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Mozilla/5.0 (iPhone) AlHamapaApp/0.3.0",
                         forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let finalURL = response.url?.absoluteString ?? urlString
        // Bounded body prefix (256 KB) — enough for title/coords.
        let body = String(decoding: data.prefix(262144), as: UTF8.self)
        return (finalURL, body)
    }
}

// MARK: - Imported-trail places via Overpass (Android Places.fetchForGpx)
//
// Named places within ~1 km of an imported route, sampled every
// ~1.4 km (max 240 samples, chunks of 40). The route coordinates are
// sent to Overpass (that is the query); results are stored on device
// per trail and work offline afterwards. Mirrors tried in order.

enum OverpassPlaces {
    static let mirrors = [
        "https://overpass-api.de/api/interpreter",
        "https://lz4.overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
    ]
    private static let filters = [
        #"["natural"~"spring|peak|cave_entrance"]"#,
        #"["amenity"~"drinking_water|parking"]"#,
        #"["tourism"~"alpine_hut|wilderness_hut|camp_site|viewpoint|picnic_site|attraction|museum"]"#,
        #"["historic"~"ruins|archaeological_site|castle|monument"]"#,
        #"["place"~"city|town|village|hamlet|locality"]"#,
    ]

    static func sampledPoints(polylines: [[Coord]],
                              spacingM: Double = 1400) -> [Coord] {
        var samples: [Coord] = []
        for line in polylines where line.count >= 2 {
            var sinceLast = spacingM
            for i in 1..<line.count {
                sinceLast += TrailMath.haversineM(line[i - 1], line[i])
                if sinceLast >= spacingM {
                    samples.append(line[i])
                    sinceLast = 0
                }
            }
            if let last = line.last { samples.append(last) }
        }
        if samples.count > 240 {
            var thin: [Coord] = []
            let step = Double(samples.count) / 240.0
            var index = 0.0
            while Int(index) < samples.count {
                thin.append(samples[Int(index)])
                index += step
            }
            samples = thin
        }
        return samples
    }

    static func query(samples: [Coord]) -> String {
        let around = samples
            .map { "\($0.lat),\($0.lon)" }
            .joined(separator: ",")
        var q = "[out:json][timeout:60];("
        for filter in filters {
            q += "nwr\(filter)[\"name\"](around:1200,\(around));"
        }
        q += ");out center tags;"
        return q
    }

    static func categoryOf(tags: [String: Any]) -> String? {
        let natural = tags["natural"] as? String ?? ""
        let amenity = tags["amenity"] as? String ?? ""
        let tourism = tags["tourism"] as? String ?? ""
        if natural == "spring" || amenity == "drinking_water" {
            return "water"
        }
        if tourism == "alpine_hut" || tourism == "wilderness_hut" {
            return "hut"
        }
        if tourism == "camp_site" { return "camp" }
        if tourism == "viewpoint" { return "viewpoint" }
        if natural == "peak" { return "peak" }
        if amenity == "parking" { return "parking" }
        if tourism == "picnic_site" { return "picnic" }
        if natural == "cave_entrance" { return "cave" }
        if tags["historic"] != nil || tourism == "attraction"
            || tourism == "museum" { return "site" }
        if tags["place"] != nil { return "settlement" }
        return nil
    }

    /// Parse one Overpass response into places (pure; fixture-tested).
    static func parse(data: Data, geometry: TrailGeometry,
                      existing: [TrailPlace]) -> [TrailPlace] {
        guard let root = (try? JSONSerialization.jsonObject(with: data))
                as? [String: Any],
              let elements = root["elements"] as? [[String: Any]]
        else { return existing }
        var found = existing
        for element in elements {
            guard let tags = element["tags"] as? [String: Any] else {
                continue
            }
            var lat = (element["lat"] as? NSNumber)?.doubleValue
            var lon = (element["lon"] as? NSNumber)?.doubleValue
            if lat == nil || lon == nil,
               let center = element["center"] as? [String: Any] {
                lat = (center["lat"] as? NSNumber)?.doubleValue
                lon = (center["lon"] as? NSNumber)?.doubleValue
            }
            guard let lat, let lon, let category = categoryOf(tags: tags)
            else { continue }
            let coord = Coord(lat: lat, lon: lon)
            let nearest = geometry.nearest(to: coord)
            guard nearest.isValid, nearest.distanceM <= 1000 else {
                continue
            }
            var nameLocal = tags["name"] as? String ?? ""
            let nameHe = tags["name:he"] as? String ?? ""
            let nameEn = tags["name:en"] as? String ?? ""
            if nameLocal == nameHe || nameLocal == nameEn { nameLocal = "" }
            let place = TrailPlace(
                id: "ov\(found.count)", category: category, coord: coord,
                distToTrailM: nearest.distanceM, nameHe: nameHe,
                nameEn: nameEn.isEmpty ? nil : nameEn,
                nameLocal: nameLocal.isEmpty ? nil : nameLocal,
                alongTrailM: nil, segmentProgressM: nil)
            if place.displayName(lang: "he").isEmpty { continue }
            let dup = found.contains { other in
                other.category == category
                    && TrailMath.haversineM(other.coord, coord) < 250
                    && sharesName(other, place)
            }
            if !dup { found.append(place) }
        }
        return found
    }

    private static func sharesName(_ a: TrailPlace,
                                   _ b: TrailPlace) -> Bool {
        let namesA = [a.nameHe, a.nameEn ?? "", a.nameLocal ?? ""]
        let namesB = [b.nameHe, b.nameEn ?? "", b.nameLocal ?? ""]
        return namesA.contains { !$0.isEmpty && namesB.contains($0) }
    }

    static func fetch(polylines: [[Coord]],
                      geometry: TrailGeometry) async throws -> [TrailPlace] {
        let samples = sampledPoints(polylines: polylines)
        var found: [TrailPlace] = []
        var start = 0
        while start < samples.count {
            let chunk = Array(samples[start..<min(start + 40, samples.count)])
            let data = try await overpass(query: query(samples: chunk))
            found = parse(data: data, geometry: geometry, existing: found)
            start += 40
        }
        // Stable ids after dedupe.
        for i in found.indices { found[i].id = "ov\(i)" }
        return found
    }

    private static func overpass(query: String) async throws -> Data {
        var lastError: Error = URLError(.cannotConnectToHost)
        for mirror in mirrors {
            do {
                var request = URLRequest(url: URL(string: mirror)!)
                request.httpMethod = "POST"
                request.timeoutInterval = 70
                request.setValue("AlHamapa/0.3.0 (iOS; personal trail app)",
                                 forHTTPHeaderField: "User-Agent")
                request.setValue("application/x-www-form-urlencoded",
                                 forHTTPHeaderField: "Content-Type")
                let encoded = query.addingPercentEncoding(
                    withAllowedCharacters: .alphanumerics
                        .union(CharacterSet(charactersIn: "-._~"))) ?? query
                request.httpBody = Data(("data=" + encoded).utf8)
                let (data, response) = try await URLSession.shared
                    .data(for: request)
                if let http = response as? HTTPURLResponse,
                   http.statusCode != 200 {
                    throw URLError(.badServerResponse)
                }
                return data
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    // On-device storage, one JSON file per imported trail.
    private static func storeURL(trailId: String) -> URL? {
        let safe = trailId.unicodeScalars.map {
            CharacterSet.alphanumerics.contains($0)
                || $0 == "-" || $0 == "_" ? Character($0) : "_"
        }
        return FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("places_\(String(safe)).json")
    }

    static func loadStored(trailId: String) -> [TrailPlace] {
        guard let url = storeURL(trailId: trailId),
              let data = try? Data(contentsOf: url),
              let places = try? JSONDecoder().decode(
                [TrailPlace].self, from: data) else { return [] }
        return places
    }

    static func store(_ places: [TrailPlace], trailId: String) {
        guard let url = storeURL(trailId: trailId) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(places) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
