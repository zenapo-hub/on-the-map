import Foundation

// MARK: - Places + key points (Phase 2a, port of Android Places.java /
// KeyPoints.java built-in data, v2.17)
//
// Built-in assets ship in the bundle exactly as on Android:
//   Resources/Places/places_<builtinId>.txt
//   Resources/KeyPoints/keypoints_<builtinId>.txt
// for the nine built-in ids (int, golan, jerusalem, kinneret, galilee,
// megiddo, valley, besor, ramon — note "int" for the Israel Trail).
//
// Places file format (one place per line, "#" lines are comments):
//   cat|latE5|lonE5|distM|nameHe|nameEn|name[|alongM]
//   cat is a two-letter code (wa/hu/ca/vi/pe/pa/si/se/pi/cv/sg);
//   latE5/lonE5 are degrees x 100000; distM is the side distance from
//   the place to the nearest trail segment; "name" is the local name,
//   empty when it equals nameHe or nameEn; alongM (metres from the
//   trail start) is present only on some segment-boundary rows.
//
// Key-points file format (tab-separated, first line is a header):
//   name  lat  lon  explanation_he  question_he  answer_he
//   source_url  dist_to_trail_m  category
//   The curated content is Hebrew only — there are no English fields.
//   question/answer are empty when the point is explanation-only.
//   Android reads only the first seven columns; dist_to_trail_m and
//   the Hebrew category are kept here because the sheet can show them.
//
// Malformed lines are skipped (Android aborted the whole file on a bad
// number; skipping keeps the rest of the trail usable). All nine
// shipped files parse with zero malformed lines (verified offline).

// MARK: - Place

struct TrailPlace: Identifiable, Hashable, Codable, Sendable {
    /// "p<index in file>", exactly as Android — the map tap callback
    /// returns this id as a string.
    var id: String
    /// Full category id: water, hut, camp, viewpoint, peak, parking,
    /// site, settlement, picnic, cave, segment (or an unknown code
    /// passed through unchanged, as Android does).
    var category: String
    var coord: Coord
    /// Side distance from the place to the nearest trail segment (m),
    /// as recorded in the file.
    var distToTrailM: Double
    /// May be empty (75 of the Israel Trail places have no Hebrew
    /// name; displayName falls back like Android).
    var nameHe: String
    var nameEn: String?
    /// Local OSM name, when it differs from nameHe/nameEn.
    var nameLocal: String?
    /// Metres from the trail start. Filled from the file's optional
    /// alongM column when present (segment boundaries), otherwise nil
    /// until the caller fills it with `annotatingAlongTrail` below.
    var alongTrailM: Double?
    /// Signed along-route position (m from the route start, negative
    /// before it, beyond totalM after the finish) once the caller
    /// annotates against a defined route. Android filters segment
    /// places to -500...totalM+500 using exactly this signed value —
    /// never a clamped projection, which would pull in far-away
    /// places. Nil when no route is defined.
    var segmentProgressM: Double?

    /// Android Place.displayName(lang): lang is "he" (default), "en",
    /// "local" or "he+local", matching the map label language.
    func displayName(lang: String) -> String {
        let he = nameHe.trimmingCharacters(in: .whitespaces)
        let en = (nameEn ?? "").trimmingCharacters(in: .whitespaces)
        var local = (nameLocal ?? "").trimmingCharacters(in: .whitespaces)
        if local.isEmpty { local = he.isEmpty ? en : he }
        func first(_ candidates: String...) -> String {
            candidates.first(where: { !$0.isEmpty }) ?? ""
        }
        switch lang {
        case "en": return first(en, local, he)
        case "local": return first(local, en, he)
        case "he+local":
            let a = first(he, en, local)
            return (!a.isEmpty && !local.isEmpty && a != local)
                ? a + " / " + local : a
        default: return first(he, local, en)
        }
    }

    func displayName(hebrew: Bool) -> String {
        displayName(lang: hebrew ? "he" : "en")
    }

    var categoryLabel: String { PlaceCategory.label(category) }
    var sfSymbolName: String { PlaceCategory.sfSymbolName(category) }
}

// MARK: - Key point

struct KeyPoint: Identifiable, Hashable, Codable, Sendable {
    /// "kp_<builtinId>_<lat x 1e6>_<lon x 1e6>", exactly as Android —
    /// the map tap callback returns this id as a string, and a future
    /// edited/deleted override keys off the same id.
    var id: String
    /// Hebrew title (the file has no English name).
    var nameHe: String
    var coord: Coord
    var explanationHe: String
    /// Nil when the point is explanation-only (no orange "?" badge).
    var questionHe: String?
    var answerHe: String?
    /// Verified source the explanation was prepared from.
    var sourceURL: String?
    /// Side distance to the trail (m), as recorded in the file.
    var distToTrailM: Double?
    /// Hebrew category word from the file (e.g. "ארכאולוגיה").
    var categoryHe: String?
    /// Viewpoint on the trail for a point that sits off it: the marker
    /// stays at the real place and the map draws a dashed line to this
    /// coordinate. Nil = the point is on the route itself. Filled by
    /// `annotatingViewCoords` (Android: nearest trail point when the
    /// point is more than 150 m from the trail).
    var viewCoord: Coord?
    /// Metres from the trail start, once annotated (see TrailPlace).
    var alongTrailM: Double?
    /// Signed along-route position, once annotated (see TrailPlace).
    /// Android shows a segment's key points for -300...totalM+300.
    var segmentProgressM: Double?

    var displayName: String { nameHe }
    var hasQuestion: Bool {
        !(questionHe ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Android displayTitle: numbered fallback for an empty title.
    func displayTitle(index: Int) -> String {
        nameHe.isEmpty
            ? L10n.t("נקודת מפתח", "Key point") + " \(index + 1)"
            : nameHe
    }

    /// Human source name for the source button (Android
    /// sourceDisplayName): Wikipedia in Hebrew, otherwise the bare
    /// host — never the long percent-encoded path on screen.
    var sourceDisplayName: String {
        guard let raw = sourceURL?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else {
            return L10n.t("קישור", "Link")
        }
        var u = raw
        if let scheme = u.range(of: "://") {
            u = String(u[scheme.upperBound...])
        }
        var host = String(u.split(separator: "/").first ?? "")
            .lowercased()
        if let colon = host.firstIndex(of: ":") {
            host = String(host[..<colon])
        }
        if host.isEmpty { return L10n.t("קישור", "Link") }
        if host.contains("wikipedia.org") {
            return L10n.t("ויקיפדיה", "Wikipedia")
        }
        if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
        return host
    }
}

// MARK: - Place categories

enum PlaceCategory {
    /// Two-letter file code -> full category id (Android catFromCode;
    /// an unknown code passes through unchanged).
    static func id(fromCode code: String) -> String {
        switch code {
        case "wa": return "water"
        case "hu": return "hut"
        case "ca": return "camp"
        case "vi": return "viewpoint"
        case "pe": return "peak"
        case "pa": return "parking"
        case "si": return "site"
        case "se": return "settlement"
        case "pi": return "picnic"
        case "cv": return "cave"
        case "sg": return "segment"
        default: return code
        }
    }

    /// Hebrew label, exactly Android catLabelHe.
    static func labelHe(_ category: String) -> String {
        switch category {
        case "water": return "מים"
        case "hut": return "בקתה"
        case "camp": return "חניון לילה"
        case "viewpoint": return "תצפית"
        case "peak": return "פסגה"
        case "parking": return "חניה"
        case "site": return "אתר"
        case "settlement": return "יישוב"
        case "picnic": return "פיקניק"
        case "cave": return "מערה"
        case "segment": return "גבול מקטע"
        default: return "מקום"
        }
    }

    /// English label (singular display word; Android's catLabelEn is a
    /// search-synonym list, e.g. "camp lodging night", not a label).
    static func labelEn(_ category: String) -> String {
        switch category {
        case "water": return "Water"
        case "hut": return "Hut"
        case "camp": return "Night camp"
        case "viewpoint": return "Viewpoint"
        case "peak": return "Peak"
        case "parking": return "Parking"
        case "site": return "Site"
        case "settlement": return "Settlement"
        case "picnic": return "Picnic"
        case "cave": return "Cave"
        case "segment": return "Segment boundary"
        default: return "Place"
        }
    }

    static func label(_ category: String) -> String {
        L10n.t(labelHe(category), labelEn(category))
    }

    /// SF Symbol for lists/sheets. The map page draws its own canvas
    /// icons keyed by the same category ids (PLACE_CATS in index.html),
    /// so these only need to read well natively. Note: no shipped
    /// place uses "hut" yet, but Android defines it, so it is mapped.
    static func sfSymbolName(_ category: String) -> String {
        switch category {
        case "water": return "drop.fill"
        case "hut": return "house.fill"
        case "camp": return "tent.fill"
        case "viewpoint": return "eye.fill"
        case "peak": return "mountain.2.fill"
        case "parking": return "p.square.fill"
        case "site": return "star.fill"
        case "settlement": return "building.2.fill"
        case "picnic": return "leaf.fill"
        case "cave": return "mountain.2"
        case "segment": return "flag.fill"
        default: return "mappin"
        }
    }
}

// MARK: - Loaders

enum PlacesLoader {
    /// Built-in places for one trail id, in file order. Empty for an
    /// unknown id or a missing asset.
    static func load(builtinId: String) -> [TrailPlace] {
        guard BuiltinTrail.all.contains(where: { $0.id == builtinId }),
              let url = Bundle.main.url(
                forResource: "places_\(builtinId)", withExtension: "txt",
                subdirectory: "Places"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return parse(text: text)
    }

    /// Parse places file text (also usable for a future GPX places
    /// file in the same format).
    static func parse(text: String) -> [TrailPlace] {
        var out: [TrailPlace] = []
        for rawLine in text.split(separator: "\n",
                                  omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let p = line.split(separator: "|",
                               omittingEmptySubsequences: false)
                .map(String.init)
            guard p.count >= 7,
                  let latE5 = Int(p[1].trimmingCharacters(in: .whitespaces)),
                  let lonE5 = Int(p[2].trimmingCharacters(in: .whitespaces)),
                  let distM = Double(p[3].trimmingCharacters(in: .whitespaces))
            else { continue }
            let lat = Double(latE5) / 100000.0
            let lon = Double(lonE5) / 100000.0
            guard abs(lat) <= 90, abs(lon) <= 180 else { continue }
            var alongM: Double? = nil
            if p.count >= 8 {
                alongM = Double(
                    p[7].trimmingCharacters(in: .whitespaces))
            }
            func optional(_ s: String) -> String? {
                let t = s.trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : t
            }
            out.append(TrailPlace(
                id: "p\(out.count)",
                category: PlaceCategory.id(
                    fromCode: p[0].trimmingCharacters(in: .whitespaces)),
                coord: Coord(lat: lat, lon: lon),
                distToTrailM: distM,
                nameHe: p[4].trimmingCharacters(in: .whitespaces),
                nameEn: optional(p[5]),
                nameLocal: optional(p[6]),
                alongTrailM: alongM,
                segmentProgressM: nil))
        }
        return out
    }
}

enum KeyPointsLoader {
    /// Curated built-in key points for one trail id, in file order
    /// (roughly trail order). Empty for an unknown id/missing asset.
    static func load(builtinId: String) -> [KeyPoint] {
        guard BuiltinTrail.all.contains(where: { $0.id == builtinId }),
              let url = Bundle.main.url(
                forResource: "keypoints_\(builtinId)",
                withExtension: "txt", subdirectory: "KeyPoints"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return parse(text: text, builtinId: builtinId)
    }

    /// Parse key-points TSV text. The first line is always the header
    /// and is skipped, exactly as Android.
    static func parse(text: String, builtinId: String) -> [KeyPoint] {
        var out: [KeyPoint] = []
        var header = true
        for rawLine in text.split(separator: "\n",
                                  omittingEmptySubsequences: false) {
            if header { header = false; continue }
            let line = rawLine.hasSuffix("\r")
                ? String(rawLine.dropLast()) : String(rawLine)
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                continue
            }
            let f = line.split(separator: "\t",
                               omittingEmptySubsequences: false)
                .map(String.init)
            guard f.count >= 7,
                  let lat = Double(f[1].trimmingCharacters(in: .whitespaces)),
                  let lon = Double(f[2].trimmingCharacters(in: .whitespaces)),
                  abs(lat) <= 90, abs(lon) <= 180 else { continue }
            func optional(_ index: Int) -> String? {
                guard index < f.count else { return nil }
                let t = f[index].trimmingCharacters(in: .whitespaces)
                return t.isEmpty ? nil : t
            }
            out.append(KeyPoint(
                id: "kp_\(builtinId)_\(Int((lat * 1e6).rounded()))"
                    + "_\(Int((lon * 1e6).rounded()))",
                nameHe: f[0].trimmingCharacters(in: .whitespaces),
                coord: Coord(lat: lat, lon: lon),
                explanationHe: f[3].trimmingCharacters(in: .whitespaces),
                questionHe: optional(4),
                answerHe: optional(5),
                sourceURL: optional(6),
                distToTrailM: f.count >= 8
                    ? Double(f[7].trimmingCharacters(in: .whitespaces))
                    : nil,
                categoryHe: optional(8),
                viewCoord: nil,
                alongTrailM: nil,
                segmentProgressM: nil))
        }
        return out
    }
}

// MARK: - Along-trail annotation
//
// The loaders stay pure file reads. The caller (AppModel) annotates
// copies against the loaded geometry / defined route when it needs
// along-trail positions for sorting or segment filtering. Each place
// costs one nearest() + one graph distance lookup; the Dijkstra from
// the anchor runs once per call, so annotate a whole array at once.

enum TrailAnnotation {
    /// Signed along-route position of a coordinate relative to the
    /// route's start->end segment (Android signedProgressOf, via
    /// RouteComputer.signedPositionM): 0 at the start projection,
    /// totalM at the finish, negative before, beyond totalM after.
    /// Nil when the route is degenerate or unreachable. Build one
    /// annotator per route and reuse it for places and key points.
    struct RouteAnnotator {
        private let geometry: TrailGeometry
        private let fromStart: TrailGeometry.GraphDistances
        private let fromEnd: TrailGeometry.GraphDistances
        private let totalM: Double

        init?(geometry: TrailGeometry, route: ComputedRoute) {
            guard let start = route.projections.first,
                  let end = route.projections.last,
                  route.totalM >= 10,
                  let fromStart = geometry.distancesFrom(
                    geometry.nearest(to: start)),
                  let fromEnd = geometry.distancesFrom(
                    geometry.nearest(to: end))
            else { return nil }
            self.geometry = geometry
            self.fromStart = fromStart
            self.fromEnd = fromEnd
            self.totalM = route.totalM
        }

        func signedProgressM(of coord: Coord) -> Double? {
            let proj = geometry.nearest(to: coord)
            let pos = RouteComputer.signedPositionM(
                dStart: geometry.distanceTo(fromStart, proj),
                dEnd: geometry.distanceTo(fromEnd, proj),
                totalM: totalM)
            return pos.isNaN ? nil : pos
        }
    }

    /// Copies with segmentProgressM filled (nil when unreachable).
    static func annotatingSegmentProgress(
        _ places: [TrailPlace], annotator: RouteAnnotator?
    ) -> [TrailPlace] {
        places.map { place in
            var copy = place
            copy.segmentProgressM = annotator?.signedProgressM(
                of: place.coord)
            return copy
        }
    }

    static func annotatingSegmentProgress(
        _ points: [KeyPoint], annotator: RouteAnnotator?
    ) -> [KeyPoint] {
        points.map { point in
            var copy = point
            copy.segmentProgressM = annotator?.signedProgressM(
                of: point.coord)
            return copy
        }
    }

    /// Copies with alongTrailM filled where it is still nil, as the
    /// along-graph distance from the trail's first geometry point.
    /// A file-provided alongM (segment boundaries) is kept. On a loop
    /// or branched trail this is the shortest graph distance from the
    /// start point, which is what Android's alongM means for the
    /// segment boundaries; prefer segmentProgressM once a route (and
    /// therefore a walking direction) is defined.
    static func annotatingAlongTrail(
        _ places: [TrailPlace], geometry: TrailGeometry
    ) -> [TrailPlace] {
        guard let anchor = alongTrailAnchor(geometry) else {
            return places
        }
        return places.map { place in
            var copy = place
            if copy.alongTrailM == nil {
                copy.alongTrailM = anchor(place.coord)
            }
            return copy
        }
    }

    static func annotatingAlongTrail(
        _ points: [KeyPoint], geometry: TrailGeometry
    ) -> [KeyPoint] {
        guard let anchor = alongTrailAnchor(geometry) else {
            return points
        }
        return points.map { point in
            var copy = point
            if copy.alongTrailM == nil {
                copy.alongTrailM = anchor(point.coord)
            }
            return copy
        }
    }

    private static func alongTrailAnchor(
        _ geometry: TrailGeometry
    ) -> ((Coord) -> Double?)? {
        guard let first = geometry.firstPoint,
              let fromStart = geometry.distancesFrom(
                geometry.nearest(to: first))
        else { return nil }
        return { coord in
            let d = geometry.distanceTo(
                fromStart, geometry.nearest(to: coord))
            return d.isNaN ? nil : d
        }
    }

    /// Copies with viewCoord filled for key points more than 150 m
    /// from the trail (Android pushKeyPoints): the dashed line target
    /// is the nearest trail point. Points already carrying a
    /// viewCoord keep it.
    static func annotatingViewCoords(
        _ points: [KeyPoint], geometry: TrailGeometry
    ) -> [KeyPoint] {
        points.map { point in
            var copy = point
            if copy.viewCoord == nil {
                let near = geometry.nearest(to: point.coord)
                if near.isValid, near.distanceM > 150 {
                    copy.viewCoord = near.point
                }
            }
            return copy
        }
    }
}

// MARK: - Map page JSON
//
// Exact payloads the bundled index.html expects. Ids are strings so
// the onPlaceTap / onKeyPointTap callbacks round-trip unchanged.

enum PlacesMapJSON {
    /// window.setPlaces(json, lang): a JSON array of
    /// {id, lat, lon, category, name, nameHe, nameEn, nameLocal},
    /// exactly as Android pushPlaces builds it. The page picks the
    /// display name from nameHe/nameEn/nameLocal by its label
    /// language; "name" is the local display name. An empty array
    /// clears the layer.
    static func string(_ places: [TrailPlace]) -> String {
        let array: [[String: Any]] = places.map { place in
            [
                "id": place.id,
                "lat": place.coord.lat,
                "lon": place.coord.lon,
                "category": place.category,
                "name": place.displayName(lang: "local"),
                "nameHe": place.nameHe,
                "nameEn": place.nameEn ?? "",
                "nameLocal": place.nameLocal ?? "",
            ]
        }
        return jsonString(array) ?? "[]"
    }
}

enum KeyPointsMapJSON {
    /// window.setKeyPoints(json): {"segment": bool, "points":
    /// [{id, lat, lon, label, q, viewLat?, viewLon?}]}, exactly as
    /// Android pushKeyPoints builds it. q=true adds the orange "?"
    /// badge. segment=false (whole trail, no defined segment) makes
    /// the page hide markers below zoom 11 and declutter by screen
    /// distance; labels show from zoom 14. Send only the points that
    /// should show — filtering is the caller's job.
    static func string(_ points: [KeyPoint],
                       segmentDefined: Bool) -> String {
        let array: [[String: Any]] = points.enumerated().map {
            index, point in
            var object: [String: Any] = [
                "id": point.id,
                "lat": point.coord.lat,
                "lon": point.coord.lon,
                "label": point.displayTitle(index: index),
                "q": point.hasQuestion,
            ]
            if let view = point.viewCoord {
                object["viewLat"] = view.lat
                object["viewLon"] = view.lon
            }
            return object
        }
        let payload: [String: Any] = [
            "segment": segmentDefined,
            "points": array,
        ]
        return jsonString(payload)
            ?? "{\"segment\":false,\"points\":[]}"
    }
}

private func jsonString(_ object: Any) -> String? {
    guard JSONSerialization.isValidJSONObject(object),
          let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.sortedKeys])
    else { return nil }
    return String(data: data, encoding: .utf8)
}
