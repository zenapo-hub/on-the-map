import Foundation

// MARK: - Basic types

struct Coord: Hashable, Codable, Sendable {
    var lat: Double
    var lon: Double
}

/// One built-in trail, exactly as Android TrailLibrary.BUILTIN (v2.17).
struct BuiltinTrail: Identifiable, Hashable, Sendable {
    let id: String
    let nameHe: String
    let nameEn: String
    let assetFile: String          // geometry, in Resources/Trails
    let elevationAsset: String?    // copied for Phase 2, not used in Phase 1 UI
    let approxLengthKm: Double

    func name(hebrew: Bool) -> String { hebrew ? nameHe : nameEn }

    static let all: [BuiltinTrail] = [
        BuiltinTrail(id: "int", nameHe: "שביל ישראל", nameEn: "Israel Trail",
                     assetFile: "trail_int.txt", elevationAsset: "trail_elev.txt",
                     approxLengthKm: 1073),
        BuiltinTrail(id: "golan", nameHe: "שביל הגולן", nameEn: "Golan Trail",
                     assetFile: "trail_golan.txt", elevationAsset: "trail_golan_elev.txt",
                     approxLengthKm: 125.3),
        BuiltinTrail(id: "jerusalem", nameHe: "שביל ירושלים", nameEn: "Jerusalem Trail",
                     assetFile: "trail_jerusalem.txt", elevationAsset: "trail_jerusalem_elev.txt",
                     approxLengthKm: 40.4),
        BuiltinTrail(id: "kinneret", nameHe: "שביל סובב כנרת", nameEn: "Kinneret Trail",
                     assetFile: "trail_kinneret.txt", elevationAsset: "trail_kinneret_elev.txt",
                     approxLengthKm: 58.3),
        BuiltinTrail(id: "galilee", nameHe: "שביל אזורי גליל עליון",
                     nameEn: "Northern Galilee Regional Trail",
                     assetFile: "trail_galilee.txt", elevationAsset: "trail_galilee_elev.txt",
                     approxLengthKm: 41.1),
        BuiltinTrail(id: "megiddo", nameHe: "שביל מגידו", nameEn: "Megiddo Trail",
                     assetFile: "trail_megiddo.txt", elevationAsset: "trail_megiddo_elev.txt",
                     approxLengthKm: 69.7),
        BuiltinTrail(id: "valley", nameHe: "שביל עמק המעיינות",
                     nameEn: "Valley of Springs Trail",
                     assetFile: "trail_valley.txt", elevationAsset: "trail_valley_elev.txt",
                     approxLengthKm: 138.9),
        BuiltinTrail(id: "besor", nameHe: "נחל הבשור - דרך נוף", nameEn: "Besor Scenic Trail",
                     assetFile: "trail_besor.txt", elevationAsset: "trail_besor_elev.txt",
                     approxLengthKm: 17.9),
        BuiltinTrail(id: "ramon", nameHe: "סובב מכתש רמון", nameEn: "Makhtesh Ramon Loop",
                     assetFile: "trail_ramon.txt", elevationAsset: "trail_ramon_elev.txt",
                     approxLengthKm: 124.7),
    ]

    static func byId(_ id: String) -> BuiltinTrail {
        all.first(where: { $0.id == id }) ?? all[0]
    }
}

/// Walking activity defaults (Android ActivityProfile.WALKING),
/// kept for the GPS filter's initial value; per-trail profiles are
/// ActivityProfile in Phase2b.swift.
enum ActivityDefaults {
    static let defaultThresholdM = 50
    static let expectedPaceKmh = 4.0
    static let minPaceKmh = 1.2
    static let maxPaceKmh = 8.0
    static let minProgressForPaceM = 500.0
    static let minElapsedForPaceSec = 600.0
    static let maxProgressSpeedMps = 3.5
    static let gpsBaseSpeedMps = 5.0
}

// MARK: - TrailMath (port of TrailMath.java)

enum TrailMath {
    static let earthR = 6_371_000.0

    static func haversineM(_ a: Coord, _ b: Coord) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dp = (b.lat - a.lat) * .pi / 180
        let dl = (b.lon - a.lon) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2)
            + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * earthR * asin(min(1, sqrt(h)))
    }

    /// Initial bearing from a to b, degrees, 0 = north, clockwise.
    static func bearingDeg(from a: Coord, to b: Coord) -> Double {
        let p1 = a.lat * .pi / 180, p2 = b.lat * .pi / 180
        let dl = (b.lon - a.lon) * .pi / 180
        let y = sin(dl) * cos(p2)
        let x = cos(p1) * sin(p2) - sin(p1) * cos(p2) * cos(dl)
        let deg = atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }

    private static func unit(_ c: Coord) -> (x: Double, y: Double, z: Double) {
        let p = c.lat * .pi / 180, l = c.lon * .pi / 180
        return (cos(p) * cos(l), cos(p) * sin(l), sin(p))
    }

    /// Spherical distance from point p to great-circle segment a-b.
    /// Returns (distance metres, nearest point on segment).
    static func pointToSegmentM(_ p: Coord, _ a: Coord, _ b: Coord)
        -> (distanceM: Double, nearest: Coord) {
        let pv = unit(p), av = unit(a), bv = unit(b)
        func dot(_ u: (x: Double, y: Double, z: Double),
                 _ v: (x: Double, y: Double, z: Double)) -> Double {
            u.x * v.x + u.y * v.y + u.z * v.z
        }
        var n = (x: av.y * bv.z - av.z * bv.y,
                 y: av.z * bv.x - av.x * bv.z,
                 z: av.x * bv.y - av.y * bv.x)
        let nLen = sqrt(dot(n, n))
        var c: (x: Double, y: Double, z: Double)
        if nLen < 1e-12 {
            c = av
        } else {
            n = (n.x / nLen, n.y / nLen, n.z / nLen)
            let d = dot(pv, n)
            var proj = (x: pv.x - d * n.x, y: pv.y - d * n.y, z: pv.z - d * n.z)
            let cLen = sqrt(dot(proj, proj))
            if cLen < 1e-12 {
                c = av
            } else {
                proj = (proj.x / cLen, proj.y / cLen, proj.z / cLen)
                let ab = dot(av, bv)
                if dot(proj, av) < ab - 1e-12 || dot(proj, bv) < ab - 1e-12 {
                    c = dot(pv, av) >= dot(pv, bv) ? av : bv
                } else {
                    c = proj
                }
            }
        }
        let nearest = Coord(
            lat: asin(max(-1, min(1, c.z))) * 180 / .pi,
            lon: atan2(c.y, c.x) * 180 / .pi)
        let cosAng = max(-1, min(1, dot(pv, c)))
        return (acos(cosAng) * earthR, nearest)
    }

    /// Effective deviation for alerting: raw distance minus half the GPS
    /// accuracy radius. Display always shows the raw distance.
    static func effectiveDeviationM(distanceM: Double, accuracyM: Double) -> Double {
        if accuracyM <= 0 || accuracyM.isNaN { return distanceM }
        return max(0, distanceM - accuracyM / 2.0)
    }

    /// Bearing relative to heading, normalised to -180...180 (0 = ahead).
    static func relativeBearingDeg(bearing: Double, heading: Double) -> Double {
        var rel = (bearing - heading).truncatingRemainder(dividingBy: 360)
        if rel > 180 { rel -= 360 }
        if rel < -180 { rel += 360 }
        return rel
    }

    static func normalizeBearingDeg(_ deg: Double) -> Double {
        let d = deg.truncatingRemainder(dividingBy: 360)
        return d < 0 ? d + 360 : d
    }
}

// MARK: - Nearest result

struct Nearest: Sendable {
    var distanceM: Double = .greatestFiniteMagnitude
    var point: Coord? = nil
    var bearingDeg: Double = 0
    var polyIdx: Int = -1
    var segIdx: Int = -1
    var t: Double = 0
    var isValid: Bool { polyIdx >= 0 && point != nil }
}

// MARK: - Trail geometry + graph (port of TrailData.java, Phase 1 subset)

/// Parses the embedded "lat,lon" asset (blank line = new polyline),
/// builds the coarse grid index for nearest queries and the merged-endpoint
/// graph for along-trail (Dijkstra) route distances.
/// Phase 1 simplification vs Android: no elevation/surface weighting,
/// no alternative-side / full-loop routing (Phase 2). Shortest graph
/// route between two projections is faithful.
final class TrailGeometry {
    /// Built-in trail this geometry came from, nil for imported /
    /// recorded trails (Phase 2 library).
    let trail: BuiltinTrail?
    private(set) var polylines: [[Coord]] = []
    /// Elevation per geometry point, aligned [polyline][point];
    /// nil where unknown. Built-ins load the bundled *_elev.txt
    /// assets; imported GPX carries <ele> values.
    private(set) var elevations: [[Double?]] = []
    private(set) var pointCount: Int = 0
    private(set) var lengthKm: Double = 0
    private(set) var bounds: (minLat: Double, maxLat: Double,
                              minLon: Double, maxLon: Double)?

    private static let cell = 0.02 // ~2.2 km latitude, as Android
    private var grid: [Int64: [(poly: Int, seg: Int)]] = [:]

    private struct Edge { let to: Int; let lengthM: Double }
    private var nodeCoords: [Coord] = []
    private var adjacency: [[Edge]] = []
    private var nodeIdByPoint: [[Int]] = []

    init(trail: BuiltinTrail) {
        self.trail = trail
        load()
        loadElevations()
        buildIndex()
        buildGraph()
    }

    /// Imported / recorded trail geometry (Phase 2 library).
    init(polylines: [[Coord]], elevations: [[Double?]] = []) {
        self.trail = nil
        self.polylines = polylines.filter { $0.count >= 2 }
        if elevations.count == polylines.count {
            // Keep alignment with the filtered polylines.
            var kept: [[Double?]] = []
            for (i, line) in polylines.enumerated() where line.count >= 2 {
                kept.append(elevations[i])
            }
            self.elevations = kept
        }
        buildIndex()
        buildGraph()
    }

    var hasElevation: Bool {
        elevations.contains { line in line.contains { $0 != nil } }
    }

    /// Bundled elevation asset: one value (or blank) per geometry
    /// point, blank line between polylines, aligned with load().
    private func loadElevations() {
        guard let trail, let asset = trail.elevationAsset else { return }
        let base = (asset as NSString).deletingPathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: "txt",
                                        subdirectory: "Trails"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return
        }
        var parsed: [[Double?]] = []
        var current: [Double?] = []
        func flush() {
            if !current.isEmpty { parsed.append(current) }
            current = []
        }
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { flush(); continue }
            current.append(Double(line))
        }
        flush()
        // Accept only when segment/point alignment matches geometry;
        // a mismatch means no elevation rather than wrong elevation.
        guard parsed.count == polylines.count,
              zip(parsed, polylines).allSatisfy({ $0.count == $1.count })
        else { return }
        elevations = parsed
    }

    private func load() {
        guard let trail else { return }
        let base = (trail.assetFile as NSString).deletingPathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: "txt",
                                        subdirectory: "Trails"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return
        }
        var current: [Coord] = []
        func flush() {
            if current.count >= 2 { polylines.append(current) }
            current = []
        }
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { flush(); continue }
            let parts = line.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.count >= 2,
                  let lat = Double(parts[0]), let lon = Double(parts[1]),
                  abs(lat) <= 90, abs(lon) <= 180 else { continue }
            current.append(Coord(lat: lat, lon: lon))
        }
        flush()
    }

    private static func cellKey(_ cx: Int, _ cy: Int) -> Int64 {
        (Int64(cx + 10000) << 32) | Int64(cy + 10000)
    }

    private func buildIndex() {
        var len = 0.0
        var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0
        for (pi, pts) in polylines.enumerated() {
            pointCount += pts.count
            for p in pts {
                minLat = min(minLat, p.lat); maxLat = max(maxLat, p.lat)
                minLon = min(minLon, p.lon); maxLon = max(maxLon, p.lon)
            }
            for si in 0..<(pts.count - 1) {
                len += TrailMath.haversineM(pts[si], pts[si + 1])
                let x0 = Int(floor(min(pts[si].lon, pts[si + 1].lon) / Self.cell))
                let x1 = Int(floor(max(pts[si].lon, pts[si + 1].lon) / Self.cell))
                let y0 = Int(floor(min(pts[si].lat, pts[si + 1].lat) / Self.cell))
                let y1 = Int(floor(max(pts[si].lat, pts[si + 1].lat) / Self.cell))
                for x in x0...x1 {
                    for y in y0...y1 {
                        grid[Self.cellKey(x, y), default: []].append((pi, si))
                    }
                }
            }
        }
        lengthKm = len / 1000.0
        if pointCount > 0 {
            bounds = (minLat, maxLat, minLon, maxLon)
        }
    }

    private func buildGraph() {
        var ids: [Int64: Int] = [:]
        func nodeId(for p: Coord) -> Int {
            let key = (Int64((p.lat * 100000).rounded()) << 32)
                | Int64(UInt32(bitPattern: Int32((p.lon * 100000).rounded())))
            if let existing = ids[key] { return existing }
            let id = nodeCoords.count
            ids[key] = id
            nodeCoords.append(p)
            adjacency.append([])
            return id
        }
        nodeIdByPoint = polylines.map { pts in pts.map { nodeId(for: $0) } }
        for (pi, pts) in polylines.enumerated() {
            for i in 1..<pts.count {
                let a = nodeIdByPoint[pi][i - 1]
                let b = nodeIdByPoint[pi][i]
                if a == b { continue }
                let w = TrailMath.haversineM(pts[i - 1], pts[i])
                if w > 0.01 {
                    adjacency[a].append(Edge(to: b, lengthM: w))
                    adjacency[b].append(Edge(to: a, lengthM: w))
                }
            }
        }
    }

    var firstPoint: Coord? { polylines.first?.first }
    var isEmpty: Bool { polylines.isEmpty }

    private func consider(_ best: inout Nearest, query: Coord, poly: Int, seg: Int) {
        let pts = polylines[poly]
        let result = TrailMath.pointToSegmentM(query, pts[seg], pts[seg + 1])
        // Deterministic tie-break (lowest polyline/segment), unlike
        // Android's grid-iteration order on exact ties.
        let isBetter = result.distanceM < best.distanceM
            || (result.distanceM == best.distanceM && best.isValid
                && (poly < best.polyIdx
                    || (poly == best.polyIdx && seg < best.segIdx)))
        if isBetter {
            let segLen = TrailMath.haversineM(pts[seg], pts[seg + 1])
            var t = segLen > 0
                ? TrailMath.haversineM(pts[seg], result.nearest) / segLen : 0
            t = max(0, min(1, t))
            best = Nearest(distanceM: result.distanceM, point: result.nearest,
                           bearingDeg: 0, polyIdx: poly, segIdx: seg, t: t)
        }
    }

    /// Nearest point on trail for any query point. Expanding-ring grid
    /// search with a full-scan fallback far from the trail (Android v1.16).
    func nearest(to query: Coord) -> Nearest {
        var best = Nearest()
        if polylines.isEmpty { return best }
        let cx = Int(floor(query.lon / Self.cell))
        let cy = Int(floor(query.lat / Self.cell))
        var proven = false
        for ring in 0...25 {
            for x in (cx - ring)...(cx + ring) {
                for y in (cy - ring)...(cy + ring) {
                    if max(abs(x - cx), abs(y - cy)) != ring { continue }
                    guard let segs = grid[Self.cellKey(x, y)] else { continue }
                    for sg in segs { consider(&best, query: query, poly: sg.poly, seg: sg.seg) }
                }
            }
            if best.distanceM != .greatestFiniteMagnitude {
                let minFarther = Double(ring) * Self.cell * 100000.0
                if minFarther > best.distanceM + Self.cell * 100000.0 {
                    proven = true; break
                }
                if ring >= 1 && best.distanceM < Double(ring) * Self.cell * 90000.0 {
                    proven = true; break
                }
            }
        }
        if !proven {
            for pi in polylines.indices {
                for si in 0..<(polylines[pi].count - 1) {
                    consider(&best, query: query, poly: pi, seg: si)
                }
            }
        }
        if let p = best.point {
            best.bearingDeg = TrailMath.bearingDeg(from: query, to: p)
        }
        return best
    }

    // MARK: Graph distances

    private func segmentLength(poly: Int, seg: Int) -> Double {
        TrailMath.haversineM(polylines[poly][seg], polylines[poly][seg + 1])
    }

    /// Dijkstra from a projection to every graph node.
    /// Returns distances and predecessor chain (prev[node] = previous node).
    private func dijkstra(from: Nearest) -> (dist: [Double], prev: [Int]) {
        let n = nodeCoords.count
        var dist = [Double](repeating: .greatestFiniteMagnitude, count: n)
        var prev = [Int](repeating: -1, count: n)
        guard from.isValid, n > 0 else { return (dist, prev) }
        let segLen = segmentLength(poly: from.polyIdx, seg: from.segIdx)
        let seedA = nodeIdByPoint[from.polyIdx][from.segIdx]
        let seedB = nodeIdByPoint[from.polyIdx][from.segIdx + 1]
        var heap = MinHeap()
        func seed(_ node: Int, _ d: Double) {
            if d < dist[node] {
                dist[node] = d
                heap.push(dist: d, node: node)
            }
        }
        seed(seedA, from.t * segLen)
        seed(seedB, (1 - from.t) * segLen)
        while let cur = heap.pop() {
            if cur.dist > dist[cur.node] { continue }
            for edge in adjacency[cur.node] {
                let nd = cur.dist + edge.lengthM
                if nd < dist[edge.to] {
                    dist[edge.to] = nd
                    prev[edge.to] = cur.node
                    heap.push(dist: nd, node: edge.to)
                }
            }
        }
        return (dist, prev)
    }

    struct GraphDistances {
        let from: Nearest
        let dist: [Double]
    }

    func distancesFrom(_ from: Nearest) -> GraphDistances? {
        guard from.isValid else { return nil }
        return GraphDistances(from: from, dist: dijkstra(from: from).dist)
    }

    /// Along-graph distance from a Distances source to a projection.
    func distanceTo(_ d: GraphDistances, _ to: Nearest) -> Double {
        guard to.isValid else { return .nan }
        let segLen = segmentLength(poly: to.polyIdx, seg: to.segIdx)
        var best = min(
            d.dist[nodeIdByPoint[to.polyIdx][to.segIdx]] + to.t * segLen,
            d.dist[nodeIdByPoint[to.polyIdx][to.segIdx + 1]] + (1 - to.t) * segLen)
        if d.from.polyIdx == to.polyIdx && d.from.segIdx == to.segIdx {
            best = min(best, abs(to.t - d.from.t) * segLen)
        }
        return best == .greatestFiniteMagnitude ? .nan : best
    }

    struct RoutePath {
        var coords: [Coord]
        var cumM: [Double]
        var totalM: Double
    }

    /// Shortest route along the trail graph between two projections.
    func routeBetween(_ from: Nearest, _ to: Nearest) -> RoutePath? {
        guard from.isValid, to.isValid,
              let fromPoint = from.point, let toPoint = to.point else { return nil }
        if from.polyIdx == to.polyIdx && from.segIdx == to.segIdx {
            let segLen = segmentLength(poly: from.polyIdx, seg: from.segIdx)
            let total = abs(to.t - from.t) * segLen
            return RoutePath(coords: [fromPoint, toPoint],
                             cumM: [0, total], totalM: total)
        }
        let (dist, prev) = dijkstra(from: from)
        let toSegLen = segmentLength(poly: to.polyIdx, seg: to.segIdx)
        let toA = nodeIdByPoint[to.polyIdx][to.segIdx]
        let toB = nodeIdByPoint[to.polyIdx][to.segIdx + 1]
        let viaA = dist[toA] + to.t * toSegLen
        let viaB = dist[toB] + (1 - to.t) * toSegLen
        let endNode = viaA <= viaB ? toA : toB
        let total = min(viaA, viaB)
        if total == .greatestFiniteMagnitude || total.isInfinite { return nil }
        let fromA = nodeIdByPoint[from.polyIdx][from.segIdx]
        let fromB = nodeIdByPoint[from.polyIdx][from.segIdx + 1]
        var chain: [Int] = []
        var cur = endNode
        while cur >= 0 {
            chain.append(cur)
            if cur == fromA || cur == fromB { break }
            cur = prev[cur]
        }
        guard let last = chain.last, last == fromA || last == fromB else {
            return nil
        }
        chain.reverse()
        var coords: [Coord] = [fromPoint]
        coords.append(contentsOf: chain.map { nodeCoords[$0] })
        coords.append(toPoint)
        var cum: [Double] = [0]
        var acc = 0.0
        for i in 1..<coords.count {
            acc += TrailMath.haversineM(coords[i - 1], coords[i])
            cum.append(acc)
        }
        return RoutePath(coords: coords, cumM: cum, totalM: acc)
    }

    // MARK: GeoJSON for the map page

    /// Same shape as Android TrailData.toGeoJson(): a FeatureCollection
    /// of LineString features with properties.kind = "trail".
    func geoJSONString() -> String {
        var out = "{\"type\":\"FeatureCollection\",\"features\":["
        var first = true
        for pts in polylines where pts.count >= 2 {
            if !first { out += "," }
            first = false
            out += "{\"type\":\"Feature\",\"properties\":{\"kind\":\"trail\"},"
            out += "\"geometry\":{\"type\":\"LineString\",\"coordinates\":["
            for (i, p) in pts.enumerated() {
                if i > 0 { out += "," }
                out += String(format: "[%.6f,%.6f]", p.lon, p.lat)
            }
            out += "]}}"
        }
        out += "]}"
        return out
    }

    static func lineGeoJSONString(coords: [Coord]) -> String {
        if coords.count < 2 {
            return "{\"type\":\"FeatureCollection\",\"features\":[]}"
        }
        var out = "{\"type\":\"Feature\",\"geometry\":{\"type\":\"LineString\",\"coordinates\":["
        for (i, p) in coords.enumerated() {
            if i > 0 { out += "," }
            out += String(format: "[%.6f,%.6f]", p.lon, p.lat)
        }
        out += "]},\"properties\":{}}"
        return out
    }
}

/// Small binary min-heap for Dijkstra.
private struct MinHeap {
    private var items: [(dist: Double, node: Int)] = []
    mutating func push(dist: Double, node: Int) {
        items.append((dist, node))
        var i = items.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            if items[parent].dist <= items[i].dist { break }
            items.swapAt(parent, i)
            i = parent
        }
    }
    mutating func pop() -> (dist: Double, node: Int)? {
        guard let first = items.first else { return nil }
        let last = items.removeLast()
        if !items.isEmpty {
            items[0] = last
            var i = 0
            while true {
                let left = 2 * i + 1, right = left + 1
                var smallest = i
                if left < items.count && items[left].dist < items[smallest].dist {
                    smallest = left
                }
                if right < items.count && items[right].dist < items[smallest].dist {
                    smallest = right
                }
                if smallest == i { break }
                items.swapAt(i, smallest)
                i = smallest
            }
        }
        return first
    }
}

// MARK: - Route points + computed route

struct RoutePoint: Identifiable, Codable, Hashable, Sendable {
    var id: String = UUID().uuidString
    var name: String = ""
    var lat: Double
    var lon: Double
    /// Phase 1 points are always snapped to the trail projection.
    var snapped: Bool = true
    var coord: Coord { Coord(lat: lat, lon: lon) }
}

struct ComputedRoute {
    var points: [RoutePoint]              // sorted in walking direction
    var projections: [Coord]
    var pointProgressM: [Double]
    var path: TrailGeometry.RoutePath
    var totalM: Double { path.totalM }

    /// Along-route progress of a location: nearest point on the route
    /// path itself (Android RouteEngine.Computed.progressOf).
    func progressOf(_ query: Coord) -> (progressM: Double, offRouteM: Double) {
        var best = Double.greatestFiniteMagnitude
        var bestProgress = 0.0
        let coords = path.coords
        guard coords.count >= 2 else { return (0, best) }
        for i in 0..<(coords.count - 1) {
            let r = TrailMath.pointToSegmentM(query, coords[i], coords[i + 1])
            if r.distanceM < best {
                best = r.distanceM
                let segLen = path.cumM[i + 1] - path.cumM[i]
                let along = TrailMath.haversineM(coords[i], r.nearest)
                bestProgress = path.cumM[i] + min(segLen, along)
            }
        }
        return (bestProgress, best)
    }
}

enum RouteComputer {
    /// Signed along-trail position relative to a start->end segment
    /// (Android RouteEngine.signedPositionM).
    static func signedPositionM(dStart: Double, dEnd: Double, totalM: Double) -> Double {
        if dStart.isNaN || dEnd.isNaN || totalM.isNaN { return .nan }
        let tol = 1.0
        let beyond = dStart - (totalM + dEnd)
        let before = dEnd - (totalM + dStart)
        if beyond >= -tol && beyond >= before { return totalM + dEnd }
        if before >= -tol { return -dStart }
        return (dStart - dEnd + totalM) / 2.0
    }

    /// Sort points by signed along-trail position in the direction set by
    /// the stored first/last points. Returns input unchanged when the
    /// direction is undefined (anchors < 10 m apart or unreachable).
    static func sortedPoints(_ points: [RoutePoint],
                             geometry: TrailGeometry) -> [RoutePoint] {
        guard points.count >= 2,
              let start = points.first, let end = points.last else { return points }
        return sorted(points, anchorStart: start, anchorEnd: end,
                      geometry: geometry)
    }

    /// Insert a new point keeping the walking direction set by the
    /// existing first/last points (Android insertSorted): a point
    /// between them becomes an intermediate, beyond the end the new
    /// finish, before the start the new start. The anchors must be the
    /// existing points, not the appended list, or a point added before
    /// the start would reverse the route.
    static func insertSorted(_ newPoint: RoutePoint,
                             into existing: [RoutePoint],
                             geometry: TrailGeometry) -> [RoutePoint] {
        guard existing.count >= 2,
              let start = existing.first, let end = existing.last else {
            return existing + [newPoint]
        }
        return sorted(existing + [newPoint], anchorStart: start,
                      anchorEnd: end, geometry: geometry)
    }

    private static func sorted(_ points: [RoutePoint],
                               anchorStart start: RoutePoint,
                               anchorEnd end: RoutePoint,
                               geometry: TrailGeometry) -> [RoutePoint] {
        let startProj = geometry.nearest(to: start.coord)
        let endProj = geometry.nearest(to: end.coord)
        guard let fromStart = geometry.distancesFrom(startProj),
              let fromEnd = geometry.distancesFrom(endProj) else { return points }
        let total = geometry.distanceTo(fromStart, endProj)
        if total.isNaN || total < 10 { return points }
        let positioned: [(point: RoutePoint, pos: Double, order: Int)] =
            points.enumerated().map { index, point in
                let proj = geometry.nearest(to: point.coord)
                let pos = signedPositionM(
                    dStart: geometry.distanceTo(fromStart, proj),
                    dEnd: geometry.distanceTo(fromEnd, proj),
                    totalM: total)
                return (point, pos.isNaN ? .greatestFiniteMagnitude : pos, index)
            }
        return positioned
            .sorted { a, b in
                if a.pos != b.pos { return a.pos < b.pos }
                return a.order < b.order
            }
            .map { $0.point }
    }

    static func compute(points: [RoutePoint],
                        geometry: TrailGeometry) -> ComputedRoute? {
        guard points.count >= 2 else { return nil }
        let sorted = sortedPoints(points, geometry: geometry)
        let nearestList = sorted.map { geometry.nearest(to: $0.coord) }
        if nearestList.contains(where: { !$0.isValid }) { return nil }
        guard let path = geometry.routeBetween(nearestList[0],
                                               nearestList[nearestList.count - 1])
        else { return nil }
        let projections = nearestList.compactMap { $0.point }
        guard projections.count == sorted.count else { return nil }
        var route = ComputedRoute(points: sorted, projections: projections,
                                  pointProgressM: [], path: path)
        route.pointProgressM = projections.enumerated().map { index, proj in
            if index == 0 { return 0 }
            if index == projections.count - 1 { return path.totalM }
            return route.progressOf(proj).progressM
        }
        return route
    }
}

// MARK: - Pace / ETA session (Android RouteEngine.onFix, simplified)

/// Persisted pace anchor for one route on one calendar day. Progress is
/// rate-clamped and lightly smoothed; pace is shown only after enough
/// progress/time and inside the sane band. Phase 1 simplification: ETA
/// uses plain remaining/pace (no Tobler elevation weighting yet), and
/// before pace is ready an estimate at the expected walking pace is
/// shown marked as an estimate (Android shows "—").
struct PaceSession: Codable, Sendable {
    var signature: String = ""
    var anchorTime: Date = .distantPast
    var anchorProgressM: Double = 0
    var smoothProgressM: Double = 0
    var lastFixTime: Date = .distantPast
}

struct RouteSnapshot: Sendable {
    var defined = false
    var progressKnown = false
    var farFromRoute = false
    var totalM: Double = 0
    var doneM: Double = 0
    var remainM: Double = 0
    var percent: Double = 0
    var paceKmh: Double? = nil
    var paceReady = false
    var etaDate: Date? = nil
    var etaIsEstimate = false
    var nextPointIndex: Int? = nil
    var nextPointRemainM: Double? = nil
}

enum PaceEngine {
    static let farFromRouteM = 500.0
    static let sessionMaxGapSec = 12.0 * 3600.0

    static func signature(trailId: String, points: [RoutePoint]) -> String {
        var s = trailId
        for p in points {
            s += String(format: "|%.6f,%.6f", p.lat, p.lon)
        }
        return s
    }

    /// Feed one accepted fix. Mutates the session; returns the snapshot.
    static func onFix(route: ComputedRoute, signature: String,
                      session: inout PaceSession,
                      lat: Double, lon: Double, now: Date,
                      profile: ActivityProfile = .walking) -> RouteSnapshot {
        var snap = RouteSnapshot()
        snap.defined = true
        snap.totalM = route.totalM
        let (rawProgress, offRoute) = route.progressOf(Coord(lat: lat, lon: lon))
        if offRoute > farFromRouteM {
            snap.farFromRoute = true
            snap.progressKnown = false
            return snap
        }
        let sameSession = session.signature == signature
        let sameDay = Calendar.current.isDate(session.anchorTime, inSameDayAs: now)
        let gapTooLong = session.lastFixTime != .distantPast
            && now.timeIntervalSince(session.lastFixTime) > sessionMaxGapSec
        if !sameSession || session.anchorTime == .distantPast || !sameDay
            || gapTooLong || rawProgress < session.anchorProgressM - 500 {
            session = PaceSession(signature: signature, anchorTime: now,
                                  anchorProgressM: rawProgress,
                                  smoothProgressM: rawProgress,
                                  lastFixTime: now)
        } else {
            let dt = max(1.0, now.timeIntervalSince(session.lastFixTime))
            let maxDelta = profile.maxProgressSpeedMps * dt + 15
            let clamped = max(session.smoothProgressM - maxDelta,
                              min(session.smoothProgressM + maxDelta, rawProgress))
            session.smoothProgressM += 0.7 * (clamped - session.smoothProgressM)
            session.lastFixTime = now
        }
        fill(route: route, session: session, now: now, snap: &snap,
             profile: profile)
        return snap
    }

    static func staticSnapshot(route: ComputedRoute,
                               profile: ActivityProfile = .walking)
        -> RouteSnapshot {
        var snap = RouteSnapshot()
        snap.defined = true
        snap.totalM = route.totalM
        snap.remainM = route.totalM
        if route.totalM > 0 {
            let hours = (route.totalM / 1000.0) / profile.expectedPaceKmh
            snap.etaDate = Date().addingTimeInterval(hours * 3600)
            snap.etaIsEstimate = true
        }
        return snap
    }

    private static func fill(route: ComputedRoute, session: PaceSession,
                             now: Date, snap: inout RouteSnapshot,
                             profile: ActivityProfile) {
        snap.progressKnown = true
        let done = max(0, min(route.totalM, session.smoothProgressM))
        snap.doneM = done
        snap.remainM = max(0, route.totalM - done)
        snap.percent = route.totalM > 0 ? 100.0 * done / route.totalM : 0
        for i in 1..<(route.points.count - 1) where route.points.count > 2 {
            if route.pointProgressM[i] > done + 20 {
                snap.nextPointIndex = i
                snap.nextPointRemainM = route.pointProgressM[i] - done
                break
            }
        }
        let doneSinceAnchor = done - session.anchorProgressM
        let elapsed = now.timeIntervalSince(session.anchorTime)
        var pace: Double? = nil
        if doneSinceAnchor >= profile.minProgressForPaceM
            && elapsed >= profile.minElapsedForPaceSec && elapsed > 0 {
            let candidate = (doneSinceAnchor / 1000.0) / (elapsed / 3600.0)
            if profile.paceSane(candidate) {
                pace = candidate
            }
        }
        if let pace {
            snap.paceKmh = pace
            snap.paceReady = true
            let hours = (snap.remainM / 1000.0) / pace
            snap.etaDate = now.addingTimeInterval(hours * 3600)
            snap.etaIsEstimate = false
        } else {
            let hours = (snap.remainM / 1000.0) / profile.expectedPaceKmh
            snap.etaDate = now.addingTimeInterval(hours * 3600)
            snap.etaIsEstimate = true
        }
    }
}
