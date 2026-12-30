import Foundation
import CryptoKit

/// Offline map-tile storage (Phase 2a), port of Android TileStore.java
/// (v2.17) essentials.
///
/// Two kinds of storage under
/// `Application Support/OnTheMap/tiles/`:
///   - Dynamic cache (`dynamic/`): tiles/glyphs seen while browsing,
///     hard-capped at 150 MB with LRU eviction by last access.
///   - Downloaded areas (`areas/<id>/tiles/` + `areas/<id>/meta.json`):
///     named, dated, separately sized and deletable corridor downloads
///     along a route. Areas are NOT counted against the dynamic cap
///     and are never auto-evicted. Each area holds its own copies, so
///     deleting an area really deletes its files and never disturbs
///     the dynamic cache or other areas.
///
/// Tile identity is the normalized URL (scheme/host lower-cased,
/// fragment and default port stripped), hashed with SHA-256 for the
/// filename; the file extension carries the content type.
/// OpenFreeMap's rotating snapshot segment
/// (…/planet/<snapshot>/{z}/{x}/{y}.pbf) is folded away during
/// normalization, so tiles downloaded under one snapshot still hit
/// after the snapshot rotates — but an actual download must fetch
/// through the current snapshot template, obtained from
/// `resolveVectorSource()` (downloadArea does this itself when a plan
/// still carries the canonical vector template).
///
/// Threading: the WKURLSchemeHandler calls in from arbitrary queues,
/// downloads run concurrently, and the UI reads area lists. All
/// mutable index state is guarded by one NSLock; the lock is only
/// ever taken inside synchronous helpers and never held across an
/// `await` (network fetches and disk reads happen outside it; writes
/// and eviction, which are small, happen inside it, mirroring
/// Android's synchronized put). That is why the class can honestly
/// be `@unchecked Sendable`.
final class TileStore: @unchecked Sendable {

    static let shared = TileStore()

    static let userAgent = "AlHamapaApp/0.2.0 (iOS; On the Map)"
    static let defaultDynamicCapBytes: Int64 = 150 * 1024 * 1024
    static let defaultMinZoom = 10
    static let defaultMaxZoom = 15
    static let defaultBufferM = 2000.0
    /// Hard tile-count cap for one corridor plan (see Plan.overCap).
    static let defaultMaxTiles = 15000
    private static let maxTileBytes = 8 * 1024 * 1024
    /// Parallel download workers. Kept low, as Android (3): tile
    /// servers are shared/community infrastructure.
    private static let downloadConcurrency = 3
    /// Pause after each network fetch, per worker (moderate rate).
    private static let pauseMsPerFetch = 75

    // MARK: - Sources & tile references

    /// A tile source: URL template with {z}/{x}/{y} placeholders.
    struct Source: Sendable, Hashable, Identifiable {
        let id: String
        let urlTemplate: String
        let contentType: String
        let minZoom: Int
        let maxZoom: Int
        /// Rough average tile size, only for Plan.estimatedBytes.
        let avgTileBytes: Int

        func url(z: Int, x: Int, y: Int) -> String {
            urlTemplate
                .replacingOccurrences(of: "{z}", with: String(z))
                .replacingOccurrences(of: "{x}", with: String(x))
                .replacingOccurrences(of: "{y}", with: String(y))
        }
    }

    /// TileJSON URL of the regular (vector) base map in style.json.
    static let vectorTileJSONURL = "https://tiles.openfreemap.org/planet"

    /// Regular (vector) base map (OpenFreeMap "planet"). This template
    /// is the CANONICAL form used for cache keys and plan counting —
    /// it is NOT directly fetchable: the live TileJSON serves tiles
    /// under a rotating snapshot path,
    /// https://tiles.openfreemap.org/planet/<snapshot>/{z}/{x}/{y}.pbf
    /// Normalization folds the snapshot away, so keys match either
    /// way. Vector tiles top out at z14 (MapLibre overzooms beyond).
    static let vectorSource = Source(
        id: "vector",
        urlTemplate: "https://tiles.openfreemap.org/planet/{z}/{x}/{y}.pbf",
        contentType: "application/x-protobuf",
        minZoom: 0, maxZoom: 14, avgTileBytes: 40 * 1024)

    /// Topographic raster layer (Israel Hiking Map, as in index.html;
    /// tiles exist to z16, 404 beyond).
    static let topoSource = Source(
        id: "topo",
        urlTemplate: "https://israelhiking.osm.org.il/Hebrew/Tiles/{z}/{x}/{y}.png",
        contentType: "image/png",
        minZoom: 7, maxZoom: 16, avgTileBytes: 80 * 1024)

    /// Topographic raster outside Israel (OpenTopoMap, tiles to z17).
    static let topoWorldSource = Source(
        id: "topo-world",
        urlTemplate: "https://tile.opentopomap.org/{z}/{x}/{y}.png",
        contentType: "image/png",
        minZoom: 0, maxZoom: 17, avgTileBytes: 60 * 1024)

    /// Aerial/satellite imagery (Esri World Imagery; note Esri's tile
    /// order is {z}/{y}/{x}).
    static let satelliteSource = Source(
        id: "satellite",
        urlTemplate: "https://server.arcgisonline.com/ArcGIS/rest/services/"
            + "World_Imagery/MapServer/tile/{z}/{y}/{x}",
        contentType: "image/jpeg",
        minZoom: 0, maxZoom: 18, avgTileBytes: 25 * 1024)

    /// Sources for a set of base modes, in regular/topo/satellite
    /// order. Topo mirrors Android's download choice: Israel Hiking
    /// Map when the corridor starts inside Israel, OpenTopoMap
    /// otherwise (the map page itself switches by map centre, so a
    /// corridor crossing the boundary can still miss some topo tiles
    /// offline — same limitation as Android).
    static func sources(for modes: Set<MapBaseMode>,
                        corridorStart: Coord?) -> [Source] {
        var sources: [Source] = []
        if modes.contains(.regular) { sources.append(vectorSource) }
        if modes.contains(.topo) {
            let inIsrael = corridorStart.map {
                $0.lat > 29.2 && $0.lat < 33.6 && $0.lon > 34.0 && $0.lon < 36.2
            } ?? true
            sources.append(inIsrael ? topoSource : topoWorldSource)
        }
        if modes.contains(.satellite) { sources.append(satelliteSource) }
        return sources
    }

    /// One tile to download / look up.
    struct TileRef: Sendable, Hashable {
        let source: Source
        let z: Int
        let x: Int
        let y: Int
        var url: String { source.url(z: z, x: x, y: y) }
        /// Stable bookkeeping key "source/z/x/y".
        var key: String { "\(source.id)/\(z)/\(x)/\(y)" }
    }

    /// A cached tile ready to serve to the map page.
    struct Entry: Sendable {
        let data: Data
        let contentType: String
        /// Area id it came from, or nil for the dynamic cache/network.
        let areaId: String?
    }

    /// A downloaded area (name/date/size for the management UI).
    /// tileCount/sizeBytes are measured from disk, so they stay
    /// truthful even after a partial/cancelled download.
    struct Area: Sendable, Identifiable {
        let id: String
        let name: String
        let createdAt: Date
        let tileCount: Int
        let sizeBytes: Int64
        let minZoom: Int
        let maxZoom: Int
        let sourceIds: [String]
    }

    enum TileStoreError: Error, Sendable {
        case noRoutePoints
        case noSources
        case emptyPlan
        case planOverCap(tiles: Int, maxTiles: Int)
        case tileJSONFailed
    }

    // MARK: - Corridor planning

    struct Plan: Sendable {
        let tiles: [TileRef]
        let maxTiles: Int
        /// True when tiles.count exceeds the hard cap. The full list
        /// is still returned so the UI can report the overage and
        /// offer a smaller zoom range; downloadArea refuses an
        /// over-cap plan unless allowOverCap is set.
        var overCap: Bool { tiles.count > maxTiles }
        /// tiles.count - maxTiles when overCap, else 0.
        var excessTiles: Int { max(0, tiles.count - maxTiles) }
        /// Rough download size from Source.avgTileBytes.
        let estimatedBytes: Int64
        /// "sourceId/z" → tile count, for UI breakdown.
        let countBySourceZoom: [String: Int]
    }

    // Slippy-map tile maths (Web Mercator). Antimeridian crossing is
    // not handled — routes here never cross it (as Android).
    static func tileX(lon: Double, z: Int) -> Int {
        let n = 1 << z
        let x = Int(floor((lon + 180.0) / 360.0 * Double(n)))
        return max(0, min(n - 1, x))
    }

    static func tileY(lat: Double, z: Int) -> Int {
        let n = 1 << z
        let clamped = max(-85.05112878, min(85.05112878, lat))
        let rad = clamped * .pi / 180.0
        let y = Int(floor(
            (1.0 - log(tan(rad) + 1.0 / cos(rad)) / .pi) / 2.0 * Double(n)))
        return max(0, min(n - 1, y))
    }

    /// Default corridor for a set of base modes: buffer 2 km,
    /// zooms 10–15 (vector clamped to 14 by its source), hard cap
    /// 15000 tiles. The vector source in the plan carries the
    /// canonical template; downloadArea resolves the live snapshot
    /// template before fetching, so the UI does not have to.
    func planCorridor(points: [Coord], modes: Set<MapBaseMode>,
                      bufferM: Double = TileStore.defaultBufferM,
                      minZoom: Int = TileStore.defaultMinZoom,
                      maxZoom: Int = TileStore.defaultMaxZoom,
                      maxTiles: Int = TileStore.defaultMaxTiles) throws -> Plan {
        try planCorridor(points: points, bufferM: bufferM,
                         minZoom: minZoom, maxZoom: maxZoom,
                         sources: Self.sources(for: modes,
                                               corridorStart: points.first),
                         maxTiles: maxTiles)
    }

    /// All tiles within bufferM of the polyline, for zooms
    /// minZoom...maxZoom clamped per source. The line is sampled
    /// densely and every tile intersecting the buffer circle around a
    /// sample is included (slight over-inclusion at the edges is
    /// intended: whole tiles, no holes). A single point plans a
    /// circle around it. Math mirrors Android planCorridor exactly.
    func planCorridor(points: [Coord],
                      bufferM: Double = TileStore.defaultBufferM,
                      minZoom: Int = TileStore.defaultMinZoom,
                      maxZoom: Int = TileStore.defaultMaxZoom,
                      sources: [Source],
                      maxTiles: Int = TileStore.defaultMaxTiles) throws -> Plan {
        guard !points.isEmpty else { throw TileStoreError.noRoutePoints }
        guard !sources.isEmpty else { throw TileStoreError.noSources }
        var tiles: [TileRef] = []
        var counts: [String: Int] = [:]
        var estimated: Int64 = 0
        for source in sources {
            let zFrom = max(minZoom, source.minZoom)
            let zTo = min(maxZoom, source.maxZoom)
            guard zFrom <= zTo else { continue }
            for z in zFrom...zTo {
                var seen = Set<Int64>()
                Self.collectCorridorTiles(points: points, bufferM: bufferM,
                                          z: z, into: &seen)
                for packed in seen.sorted() {
                    let x = Int(packed >> 32)
                    let y = Int(packed & 0xffffffff)
                    tiles.append(TileRef(source: source, z: z, x: x, y: y))
                }
                counts["\(source.id)/\(z)"] = seen.count
                estimated += Int64(seen.count) * Int64(source.avgTileBytes)
            }
        }
        return Plan(tiles: tiles, maxTiles: maxTiles,
                    estimatedBytes: estimated, countBySourceZoom: counts)
    }

    private static func collectCorridorTiles(points: [Coord], bufferM: Double,
                                             z: Int, into out: inout Set<Int64>) {
        // Sample spacing: at most half a tile / half the buffer, so
        // the union of buffer circles has no gaps along the line.
        let midLat = points[points.count / 2].lat
        let tileGroundM = 40075016.686 * cos(midLat * .pi / 180.0)
            / Double(1 << z)
        let stepM = max(50, min(min(bufferM / 2, tileGroundM / 2), 1000))
        // Circle radius padded by half a step: covers corridor points
        // midway between two samples.
        let radiusM = bufferM + stepM / 2
        if points.count == 1 {
            addCircleTiles(lat: points[0].lat, lon: points[0].lon,
                           radiusM: radiusM, z: z, into: &out)
            return
        }
        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let segM = haversineM(a, b)
            let steps = max(1, Int(ceil(segM / stepM)))
            for s in 0...steps {
                let f = Double(s) / Double(steps)
                addCircleTiles(lat: a.lat + (b.lat - a.lat) * f,
                               lon: a.lon + (b.lon - a.lon) * f,
                               radiusM: radiusM, z: z, into: &out)
            }
        }
    }

    private static func addCircleTiles(lat: Double, lon: Double,
                                       radiusM: Double, z: Int,
                                       into out: inout Set<Int64>) {
        let dLat = radiusM / 111320.0
        let cosLat = max(0.01, cos(lat * .pi / 180.0))
        let dLon = radiusM / (111320.0 * cosLat)
        let x0 = tileX(lon: lon - dLon, z: z)
        let x1 = tileX(lon: lon + dLon, z: z)
        let y0 = tileY(lat: lat + dLat, z: z)
        let y1 = tileY(lat: lat - dLat, z: z)
        guard x0 <= x1, y0 <= y1 else { return }
        for x in x0...x1 {
            for y in y0...y1 {
                out.insert((Int64(x) << 32) | Int64(y))
            }
        }
    }

    private static func haversineM(_ a: Coord, _ b: Coord) -> Double {
        let r = 6371000.0
        let dLat = (b.lat - a.lat) * .pi / 180.0
        let dLon = (b.lon - a.lon) * .pi / 180.0
        let h = sin(dLat / 2) * sin(dLat / 2)
            + cos(a.lat * .pi / 180.0) * cos(b.lat * .pi / 180.0)
            * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }

    // MARK: - URL normalization & allowlist

    /// The only hosts the dynamic fetch-through will ever contact:
    /// the four tile hosts plus glyphs (same OpenFreeMap host; the
    /// style has no sprite). Path prefixes are checked too, so this
    /// cannot be used as a general-purpose proxy.
    static let allowedHosts: Set<String> = [
        "tiles.openfreemap.org",
        "israelhiking.osm.org.il",
        "tile.opentopomap.org",
        "server.arcgisonline.com",
    ]

    static func isAllowedRemoteURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host) else { return false }
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .percentEncodedPath ?? url.path
        switch host {
        case "tiles.openfreemap.org":
            // TileJSON itself, vector tiles, and glyphs.
            return path == "/planet" || path.hasPrefix("/planet/")
                || path.hasPrefix("/fonts/")
        case "israelhiking.osm.org.il":
            return path.hasPrefix("/Hebrew/Tiles/")
        case "tile.opentopomap.org":
            // /{z}/{x}/{y}.png
            let parts = path.split(separator: "/")
            return parts.count == 3
                && parts[0].allSatisfy(\.isNumber)
                && parts[1].allSatisfy(\.isNumber)
                && parts[2].hasSuffix(".png")
                && parts[2].dropLast(4).allSatisfy(\.isNumber)
        case "server.arcgisonline.com":
            return path.hasPrefix(
                "/ArcGIS/rest/services/World_Imagery/MapServer/tile/")
        default:
            return false
        }
    }

    /// Normalized URL used as the tile key (fragment/default port
    /// stripped, scheme+host lower-cased; path and query preserved
    /// as-is, except OpenFreeMap's rotating snapshot segment, which
    /// is folded away so a tile keeps its identity across snapshot
    /// rotations). Unparseable input is returned trimmed, as Android.
    static func normalizeURL(_ urlString: String) -> String {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty
        else { return trimmed }
        components.scheme = scheme
        components.host = host
        components.fragment = nil
        components.user = nil
        components.password = nil
        if let port = components.port,
           (scheme == "http" && port == 80)
            || (scheme == "https" && port == 443) {
            components.port = nil
        }
        if host == "tiles.openfreemap.org" {
            let path = components.percentEncodedPath
            // /planet/<snapshot>/<z>/<x>/<y>.pbf → /planet/<z>/<x>/<y>.pbf
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count == 6, parts[0].isEmpty, parts[1] == "planet",
               !parts[2].isEmpty,
               parts[3].allSatisfy(\.isNumber),
               parts[4].allSatisfy(\.isNumber),
               parts[5].hasSuffix(".pbf"),
               parts[5].dropLast(4).allSatisfy(\.isNumber) {
                components.percentEncodedPath =
                    "/planet/\(parts[3])/\(parts[4])/\(parts[5])"
            }
        }
        return components.string ?? trimmed
    }

    static func keyForURL(_ urlString: String) -> String {
        let digest = SHA256.hash(data: Data(normalizeURL(urlString).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func extForContentType(_ contentType: String?,
                                          urlString: String) -> String {
        let ct = (contentType ?? "")
            .split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        switch ct {
        case "image/png": return "png"
        case "image/jpeg": return "jpg"
        case "image/webp": return "webp"
        case "application/x-protobuf",
             "application/vnd.mapbox-vector-tile": return "pbf"
        case "application/json": return "json"
        default: break
        }
        // Fall back to the URL extension (glyph .pbf, tile .png, …).
        let path = urlString.split(whereSeparator: { $0 == "?" || $0 == "#" })
            .first.map(String.init) ?? urlString
        if let dot = path.lastIndex(of: ".") {
            let ext = path[path.index(after: dot)...].lowercased()
            if (2...5).contains(ext.count),
               ext.allSatisfy({ $0.isLetter || $0.isNumber }) {
                return ext
            }
        }
        return "bin"
    }

    private static func contentTypeForExt(_ ext: String) -> String {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "pbf": return "application/x-protobuf"
        case "json": return "application/json"
        case "css": return "text/css"
        case "js": return "application/javascript"
        default: return "application/octet-stream"
        }
    }

    // MARK: - Storage

    private struct Stored {
        let hash: String        // sha256 of normalized URL = filename stem
        var fileURL: URL
        var contentType: String
        var size: Int64
        var lastAccessSeq: Int64  // monotonic; seeded from file mtime
        let areaId: String?       // nil = dynamic
    }

    private struct AreaMeta: Codable {
        var name: String
        var createdAt: TimeInterval
        var minZoom: Int
        var maxZoom: Int
        var sourceIds: [String]
    }

    /// `Application Support/OnTheMap/tiles` (or an injected root in
    /// tests). Exposed read-only so the UI/report can state paths.
    let rootURL: URL
    private let dynamicDir: URL
    private let areasDir: URL
    private let dynamicCapBytes: Int64
    private let session: URLSession

    private let lock = NSLock()
    // Everything below is guarded by `lock`.
    private var dynamicIndex: [String: Stored] = [:]
    private var areaIndex: [String: Stored] = [:]
    private var accessSeq: Int64 = 0
    private var dynamicBytes: Int64 = 0
    private var resolvedVector: (source: Source, fetchedAt: Date)?

    /// App store: Application Support/OnTheMap/tiles/{dynamic,areas}.
    convenience init() {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.init(rootURL: support
            .appendingPathComponent("OnTheMap", isDirectory: true)
            .appendingPathComponent("tiles", isDirectory: true))
    }

    /// Root/cap override exists mainly for tests.
    init(rootURL: URL,
         dynamicCapBytes: Int64 = TileStore.defaultDynamicCapBytes) {
        self.rootURL = rootURL
        self.dynamicDir = rootURL.appendingPathComponent("dynamic",
                                                         isDirectory: true)
        self.areasDir = rootURL.appendingPathComponent("areas",
                                                       isDirectory: true)
        self.dynamicCapBytes = dynamicCapBytes
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": Self.userAgent]
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil   // this store is the cache
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)
        let fm = FileManager.default
        try? fm.createDirectory(at: dynamicDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: areasDir, withIntermediateDirectories: true)
        // Tiles are re-downloadable; keep them out of iCloud backup.
        var root = rootURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        refresh()
    }

    /// Re-scan disk into the in-memory index (init already does).
    func refresh() {
        lock.lock()
        defer { lock.unlock() }
        dynamicIndex = scanDir(dynamicDir, areaId: nil)
        dynamicBytes = dynamicIndex.values.reduce(0) { $0 + $1.size }
        areaIndex = [:]
        let fm = FileManager.default
        let areaDirs = (try? fm.contentsOfDirectory(
            at: areasDir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for dir in areaDirs {
            let isDir = (try? dir.resourceValues(
                forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            // First area wins the lookup index; each area still owns
            // its copy on disk.
            for (hash, stored) in scanDir(
                dir.appendingPathComponent("tiles", isDirectory: true),
                areaId: dir.lastPathComponent) where areaIndex[hash] == nil {
                areaIndex[hash] = stored
            }
        }
    }

    /// Caller must hold `lock` (assigns accessSeq).
    private func scanDir(_ dir: URL, areaId: String?) -> [String: Stored] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey,
                                         .fileSizeKey, .isRegularFileKey])
        else { return [:] }
        var entries: [(url: URL, modified: Date, size: Int64)] = []
        for file in files {
            guard let values = try? file.resourceValues(
                    forKeys: [.contentModificationDateKey, .fileSizeKey,
                               .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            entries.append((file, values.contentModificationDate ?? .distantPast,
                            Int64(values.fileSize ?? 0)))
        }
        // Oldest first so accessSeq ordering matches mtime (LRU seed);
        // a duplicate hash under another extension keeps the newest.
        entries.sort { $0.modified < $1.modified }
        var index: [String: Stored] = [:]
        for entry in entries {
            let name = entry.url.lastPathComponent
            let hash = entry.url.deletingPathExtension().lastPathComponent
            guard name.contains("."), hash.count == 64,
                  hash.allSatisfy({ $0.isNumber || ("a"..."f").contains($0) })
            else { continue }   // tmp/foreign files
            accessSeq += 1
            index[hash] = Stored(
                hash: hash, fileURL: entry.url,
                contentType: Self.contentTypeForExt(entry.url.pathExtension),
                size: entry.size, lastAccessSeq: accessSeq, areaId: areaId)
        }
        return index
    }

    // MARK: Dynamic cache / lookup

    /// Cache lookup: dynamic cache first, then any downloaded area.
    /// Touches LRU order on a dynamic hit. Reads from disk every
    /// time (no in-memory bytes). The disk read itself happens
    /// outside the lock; a file evicted/deleted mid-read simply
    /// reads as a miss.
    func cachedEntry(forRemoteURL urlString: String) -> Entry? {
        let hash = Self.keyForURL(urlString)
        lock.lock()
        let dynamic = dynamicIndex[hash]
        let area = dynamic == nil ? areaIndex[hash] : nil
        lock.unlock()
        if let dynamic {
            if let data = Self.readTileFile(dynamic.fileURL) {
                lock.lock()
                if dynamicIndex[hash] != nil {
                    accessSeq += 1
                    dynamicIndex[hash]?.lastAccessSeq = accessSeq
                }
                lock.unlock()
                Self.touchThrottled(dynamic.fileURL)
                return Entry(data: data, contentType: dynamic.contentType,
                             areaId: nil)
            }
            // Vanished/corrupt: forget it, then try areas.
            lock.lock()
            if let current = dynamicIndex[hash],
               current.fileURL == dynamic.fileURL {
                dynamicIndex.removeValue(forKey: hash)
                dynamicBytes -= current.size
            }
            let areaFallback = areaIndex[hash]
            lock.unlock()
            if let areaFallback,
               let data = Self.readTileFile(areaFallback.fileURL) {
                return Entry(data: data, contentType: areaFallback.contentType,
                             areaId: areaFallback.areaId)
            }
            return nil
        }
        if let area, let data = Self.readTileFile(area.fileURL) {
            return Entry(data: data, contentType: area.contentType,
                         areaId: area.areaId)
        }
        return nil
    }

    func hasCached(urlString: String) -> Bool {
        let hash = Self.keyForURL(urlString)
        lock.lock()
        defer { lock.unlock() }
        return dynamicIndex[hash] != nil || areaIndex[hash] != nil
    }

    /// Store a tile seen while browsing. Evicts LRU dynamic tiles
    /// until the cache is within its cap. Returns false when the
    /// tile alone exceeds the cap (or the write failed) — the caller
    /// still serves the bytes it already has.
    @discardableResult
    func putDynamic(urlString: String, data: Data,
                    contentType: String?) -> Bool {
        guard !data.isEmpty, Int64(data.count) <= dynamicCapBytes else {
            return false
        }
        let hash = Self.keyForURL(urlString)
        lock.lock()
        defer { lock.unlock() }
        guard let stored = writeTileLocked(dir: dynamicDir, hash: hash,
                                           urlString: urlString, data: data,
                                           contentType: contentType,
                                           areaId: nil)
        else { return false }
        let prev = dynamicIndex.updateValue(stored, forKey: hash)
        dynamicBytes += stored.size - (prev?.size ?? 0)
        if let prev, prev.fileURL != stored.fileURL {
            try? FileManager.default.removeItem(at: prev.fileURL)
        }
        evictDynamicLocked(keepHash: hash)
        return dynamicIndex[hash] != nil
    }

    /// Evict least-recently-accessed dynamic tiles until within cap.
    /// The just-written tile (keepHash) is evicted last.
    /// Caller must hold `lock`.
    private func evictDynamicLocked(keepHash: String) {
        while dynamicBytes > dynamicCapBytes, dynamicIndex.count > 1 {
            var lru: Stored?
            for stored in dynamicIndex.values where stored.hash != keepHash {
                if lru == nil || stored.lastAccessSeq < lru!.lastAccessSeq {
                    lru = stored
                }
            }
            guard let victim = lru else { break }
            dynamicIndex.removeValue(forKey: victim.hash)
            dynamicBytes -= victim.size
            try? FileManager.default.removeItem(at: victim.fileURL)
        }
    }

    /// Delete every dynamic-cache tile. Areas are untouched.
    /// Returns bytes freed.
    @discardableResult
    func clearDynamic() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        let freed = dynamicBytes
        let fm = FileManager.default
        for stored in dynamicIndex.values {
            try? fm.removeItem(at: stored.fileURL)
        }
        dynamicIndex = [:]
        dynamicBytes = 0
        // Sweep orphans/tmp files the index did not know about.
        if let left = try? fm.contentsOfDirectory(at: dynamicDir,
                                                  includingPropertiesForKeys: nil) {
            for file in left { try? fm.removeItem(at: file) }
        }
        return freed
    }

    func dynamicSizeBytes() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return dynamicBytes
    }

    func dynamicTileCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return dynamicIndex.count
    }

    func dynamicCap() -> Int64 { dynamicCapBytes }

    func totalSizeBytes() -> Int64 {
        dynamicSizeBytes() + listAreas().reduce(0) { $0 + $1.sizeBytes }
    }

    // MARK: Areas

    /// All downloaded areas, newest first.
    func listAreas() -> [Area] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(
            at: areasDir, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var areas: [Area] = []
        for dir in dirs {
            let isDir = (try? dir.resourceValues(
                forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { areas.append(readArea(dir: dir)) }
        }
        return areas.sorted { $0.createdAt > $1.createdAt }
    }

    private func readArea(dir: URL) -> Area {
        let meta = loadMeta(dir: dir)
        let tilesDir = dir.appendingPathComponent("tiles", isDirectory: true)
        var count = 0
        var size: Int64 = 0
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(
            at: tilesDir, includingPropertiesForKeys: [.fileSizeKey]) {
            for file in files {
                let hash = file.deletingPathExtension().lastPathComponent
                guard hash.count == 64,
                      hash.allSatisfy({ $0.isNumber || ("a"..."f").contains($0) })
                else { continue }
                count += 1
                size += Int64((try? file.resourceValues(
                    forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        let fallbackDate = (try? dir.resourceValues(
            forKeys: [.contentModificationDateKey])
            .contentModificationDate) ?? .distantPast
        return Area(id: dir.lastPathComponent,
                    name: meta?.name ?? dir.lastPathComponent,
                    createdAt: meta.map {
                        Date(timeIntervalSince1970: $0.createdAt)
                    } ?? fallbackDate,
                    tileCount: count, sizeBytes: size,
                    minZoom: meta?.minZoom ?? 0,
                    maxZoom: meta?.maxZoom ?? 0,
                    sourceIds: meta?.sourceIds ?? [])
    }

    private func loadMeta(dir: URL) -> AreaMeta? {
        let url = dir.appendingPathComponent("meta.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AreaMeta.self, from: data)
    }

    private func createArea(name: String, minZoom: Int, maxZoom: Int,
                            sourceIds: [String]) -> String {
        let now = Date()
        let millis = Int64(now.timeIntervalSince1970 * 1000)
        let random = String(format: "%06x", Int.random(in: 0...0xffffff))
        let id = "a\(millis)-\(random)"
        let dir = areasDir.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(
            at: dir.appendingPathComponent("tiles", isDirectory: true),
            withIntermediateDirectories: true)
        let meta = AreaMeta(name: name, createdAt: now.timeIntervalSince1970,
                            minZoom: minZoom, maxZoom: maxZoom,
                            sourceIds: sourceIds)
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: dir.appendingPathComponent("meta.json"),
                            options: .atomic)
        }
        return id
    }

    private static func isValidAreaId(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-"
        }
    }

    /// Store one tile inside an area (download path).
    @discardableResult
    func putAreaTile(areaId: String, urlString: String, data: Data,
                     contentType: String?) -> Bool {
        guard Self.isValidAreaId(areaId), !data.isEmpty else { return false }
        let tilesDir = areasDir.appendingPathComponent(areaId, isDirectory: true)
            .appendingPathComponent("tiles", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: tilesDir, withIntermediateDirectories: true)
        let hash = Self.keyForURL(urlString)
        lock.lock()
        defer { lock.unlock() }
        guard let stored = writeTileLocked(dir: tilesDir, hash: hash,
                                           urlString: urlString, data: data,
                                           contentType: contentType,
                                           areaId: areaId)
        else { return false }
        if areaIndex[hash] == nil { areaIndex[hash] = stored }
        return true
    }

    private func indexHasAreaTile(areaId: String, hash: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return areaIndex[hash]?.areaId == areaId
    }

    /// True when this area already holds its own copy of the tile.
    /// (Directory scan — for single UI checks, not per-tile loops.)
    func areaHasTile(areaId: String, urlString: String) -> Bool {
        guard Self.isValidAreaId(areaId) else { return false }
        let hash = Self.keyForURL(urlString)
        let tilesDir = areasDir.appendingPathComponent(areaId, isDirectory: true)
            .appendingPathComponent("tiles", isDirectory: true)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: tilesDir, includingPropertiesForKeys: nil) else { return false }
        return files.contains {
            $0.deletingPathExtension().lastPathComponent == hash
        }
    }

    /// Delete an area and all its tile files. The dynamic cache and
    /// other areas are untouched. Returns bytes freed, or nil if no
    /// such area.
    @discardableResult
    func deleteArea(id: String) -> Int64? {
        guard Self.isValidAreaId(id) else { return nil }
        let dir = areasDir.appendingPathComponent(id, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path,
                                             isDirectory: &isDir),
              isDir.boolValue else { return nil }
        let freed = readArea(dir: dir).sizeBytes
        try? FileManager.default.removeItem(at: dir)
        // Drop index entries that pointed into this area; a tile also
        // held by another area reappears via the rescan.
        refresh()
        return freed
    }

    // MARK: File helpers

    /// Atomic write (Foundation writes a temp file and renames) of
    /// one tile. Caller must hold `lock`.
    private func writeTileLocked(dir: URL, hash: String, urlString: String,
                                 data: Data, contentType: String?,
                                 areaId: String?) -> Stored? {
        let ext = Self.extForContentType(contentType, urlString: urlString)
        let trimmed = contentType?
            .split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let ct = (trimmed?.isEmpty == false) ? trimmed!
            : Self.contentTypeForExt(ext)
        let target = dir.appendingPathComponent("\(hash).\(ext)")
        do {
            try data.write(to: target, options: .atomic)
        } catch {
            return nil
        }
        accessSeq += 1
        return Stored(hash: hash, fileURL: target, contentType: ct,
                      size: Int64(data.count), lastAccessSeq: accessSeq,
                      areaId: areaId)
    }

    private static func readTileFile(_ url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url),
              !data.isEmpty, data.count <= maxTileBytes else { return nil }
        return data
    }

    /// Persist LRU order across restarts, at most once a minute per
    /// tile (in-memory order is exact within the session).
    private static func touchThrottled(_ url: URL) {
        let fm = FileManager.default
        let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate]
            as? Date
        if let modified, Date().timeIntervalSince(modified) > 60 {
            try? fm.setAttributes([.modificationDate: Date()],
                                  ofItemAtPath: url.path)
        }
    }

    // MARK: - Fetching

    private struct Fetched {
        let status: Int
        let data: Data?
        let contentType: String?
    }

    /// One HTTP GET through the shared session (identifying
    /// User-Agent, no URL cache). Redirects are followed by
    /// URLSession, but a redirect landing outside the allowlist is
    /// rejected. Returns nil on transport error/cancellation.
    private func fetch(url: URL, timeout: TimeInterval = 15) async -> Fetched? {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        // No Accept-Encoding override: URLSession negotiates gzip and
        // decompresses transparently, so stored/served bytes are the
        // plain tile (served without a Content-Encoding header).
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if let finalURL = http.url, !Self.isAllowedRemoteURL(finalURL) {
                return Fetched(status: -1, data: nil, contentType: nil)
            }
            guard http.statusCode == 200, !data.isEmpty,
                  data.count <= Self.maxTileBytes else {
                return Fetched(status: http.statusCode, data: nil,
                               contentType: nil)
            }
            return Fetched(
                status: 200, data: data,
                contentType: http.value(forHTTPHeaderField: "Content-Type")
                    ?? http.mimeType)
        } catch {
            return nil
        }
    }

    /// Fetch-through for the scheme handler: cache-first (dynamic,
    /// then areas), else network + store in the dynamic cache.
    /// Returns nil for non-allowlisted URLs and on fetch failure
    /// (the scheme handler then fails the load and MapLibre shows
    /// its own tile error). An http:// URL for an allowed host is
    /// upgraded to https before keying/fetching.
    ///
    /// One deliberate exception: the vector TileJSON
    /// (…/planet) is network-first with a short timeout, falling
    /// back to the cached copy offline. Cache-first would pin the
    /// map to a stale snapshot template after OpenFreeMap rotates
    /// it (cached tiles would still hit thanks to normalization,
    /// but every uncached tile would fetch a dead snapshot URL);
    /// never caching it would break the vector map offline even
    /// with all tiles downloaded, which is how Android behaves
    /// (its intercept skips the TileJSON and relies on WebView HTTP
    /// cache). Airplane-mode failure is immediate; a merely slow
    /// connection can delay first map load by up to the timeout.
    func data(forRemoteURL url: URL) async -> (data: Data, contentType: String)? {
        guard Self.isAllowedRemoteURL(url),
              var components = URLComponents(url: url,
                                             resolvingAgainstBaseURL: false)
        else { return nil }
        components.scheme = "https"
        guard let httpsURL = components.url else { return nil }
        let urlString = httpsURL.absoluteString
        let isTileJSON = httpsURL.host?.lowercased() == "tiles.openfreemap.org"
            && (URLComponents(url: httpsURL, resolvingAgainstBaseURL: false)?
                .percentEncodedPath == "/planet")
        if isTileJSON {
            if let fetched = await fetch(url: httpsURL, timeout: 8),
               fetched.status == 200, let data = fetched.data {
                let ct = fetched.contentType ?? "application/json"
                putDynamic(urlString: urlString, data: data, contentType: ct)
                cacheResolvedVector(fromTileJSON: data)
                return (data, ct)
            }
            if let hit = cachedEntry(forRemoteURL: urlString) {
                return (hit.data, hit.contentType)
            }
            return nil
        }
        if let hit = cachedEntry(forRemoteURL: urlString) {
            return (hit.data, hit.contentType)
        }
        guard let fetched = await fetch(url: httpsURL),
              fetched.status == 200, let data = fetched.data else {
            return nil
        }
        let ct = fetched.contentType
            ?? Self.contentTypeForExt(
                Self.extForContentType(nil, urlString: urlString))
        putDynamic(urlString: urlString, data: data, contentType: ct)
        return (data, ct)
    }

    // MARK: Vector source resolution

    /// The current vector tile template (snapshot path included),
    /// fetched from the live TileJSON once and cached in memory for
    /// 12 hours (also refreshed whenever the map page loads the
    /// TileJSON through data(forRemoteURL:)). Throws when the
    /// TileJSON cannot be fetched/parsed — a download through the
    /// canonical template would 404, so it is never silently
    /// substituted, as Android.
    func resolveVectorSource() async throws -> Source {
        if let cached = cachedResolvedVector() { return cached }
        guard let url = URL(string: Self.vectorTileJSONURL),
              let fetched = await fetch(url: url),
              fetched.status == 200, let data = fetched.data,
              let source = Self.sourceFromTileJSON(data) else {
            throw TileStoreError.tileJSONFailed
        }
        // Keep the TileJSON itself cached for offline map loads.
        putDynamic(urlString: Self.vectorTileJSONURL, data: data,
                   contentType: fetched.contentType ?? "application/json")
        cacheResolvedVector(source)
        return source
    }

    private func cachedResolvedVector() -> Source? {
        lock.lock()
        defer { lock.unlock() }
        guard let resolved = resolvedVector,
              Date().timeIntervalSince(resolved.fetchedAt) < 12 * 3600
        else { return nil }
        return resolved.source
    }

    private func cacheResolvedVector(_ source: Source) {
        lock.lock()
        resolvedVector = (source, Date())
        lock.unlock()
    }

    private func cacheResolvedVector(fromTileJSON data: Data) {
        if let source = Self.sourceFromTileJSON(data) {
            cacheResolvedVector(source)
        }
    }

    /// Pure TileJSON → Source parsing (first entry of "tiles":[…]).
    static func sourceFromTileJSON(_ data: Data) -> Source? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let tiles = dict["tiles"] as? [String],
              let template = tiles.first,
              template.contains("{z}"), template.contains("{x}"),
              template.contains("{y}"),
              let probe = URL(string: template
                .replacingOccurrences(of: "{z}", with: "0")
                .replacingOccurrences(of: "{x}", with: "0")
                .replacingOccurrences(of: "{y}", with: "0")),
              isAllowedRemoteURL(probe) else { return nil }
        return Source(id: vectorSource.id, urlTemplate: template,
                      contentType: vectorSource.contentType,
                      minZoom: vectorSource.minZoom,
                      maxZoom: vectorSource.maxZoom,
                      avgTileBytes: vectorSource.avgTileBytes)
    }

    // MARK: - Downloading an area

    /// Progress: (done, total, bytesSoFar). Called on the download
    /// task's executor, never while holding the store lock; hop to
    /// the main actor in the callback for UI updates.
    typealias DownloadProgress =
        @Sendable (_ done: Int, _ total: Int, _ bytes: Int64) -> Void

    struct DownloadResult: Sendable {
        let areaId: String
        let total: Int
        let downloaded: Int
        let copiedExisting: Int
        let failed: Int
        let cancelled: Bool
        let sizeBytes: Int64
    }

    private enum TileOutcome: Sendable {
        case downloaded(bytes: Int64)
        case copied(bytes: Int64)
        case failed
        case skipped   // cancellation before this tile started
    }

    /// Download a planned corridor into a new named area. Tiles
    /// already in the dynamic cache or another area are copied in
    /// without network traffic; tiles already in the new area are
    /// skipped. Missing tiles (404, e.g. topo beyond coverage)
    /// count as failed and do not abort the run. Cancelling the
    /// surrounding Task keeps the partial area (its tiles are usable
    /// offline; the user can delete it from the areas list) and
    /// reports cancelled=true instead of throwing.
    ///
    /// Throws TileStoreError.planOverCap when plan.overCap and
    /// allowOverCap is false (nothing is created then), and
    /// TileStoreError.tileJSONFailed when the plan carries canonical
    /// vector tiles but the live snapshot template cannot be
    /// resolved (nothing is created then either).
    func downloadArea(name: String, plan: Plan,
                      allowOverCap: Bool = false,
                      progress: DownloadProgress? = nil) async throws
        -> DownloadResult {
        if plan.overCap, !allowOverCap {
            throw TileStoreError.planOverCap(tiles: plan.tiles.count,
                                             maxTiles: plan.maxTiles)
        }
        guard !plan.tiles.isEmpty else { throw TileStoreError.emptyPlan }
        if Task.isCancelled { throw CancellationError() }

        // Resolve the live vector snapshot template if the plan was
        // built from the canonical source (modes-based planning).
        var tiles = plan.tiles
        let needsVector = tiles.contains {
            $0.source.id == Self.vectorSource.id
                && $0.source.urlTemplate == Self.vectorSource.urlTemplate
        }
        if needsVector {
            let resolved = try await resolveVectorSource()
            tiles = tiles.map { tile in
                tile.source.id == Self.vectorSource.id
                    ? TileRef(source: resolved, z: tile.z, x: tile.x, y: tile.y)
                    : tile
            }
        }

        let minZoom = tiles.map(\.z).min() ?? 0
        let maxZoom = tiles.map(\.z).max() ?? 0
        var sourceIds: [String] = []
        for tile in tiles where !sourceIds.contains(tile.source.id) {
            sourceIds.append(tile.source.id)
        }
        let areaId = createArea(name: name, minZoom: minZoom,
                                maxZoom: maxZoom, sourceIds: sourceIds)
        let total = tiles.count
        progress?(0, total, 0)

        var done = 0
        var downloaded = 0
        var copied = 0
        var failed = 0
        var bytes: Int64 = 0
        var nextIndex = 0

        // Bounded-concurrency window over a task group; outcomes are
        // tallied serially here, so progress is monotonic.
        await withTaskGroup(of: TileOutcome.self) { group in
            // Enqueue is inlined (no nested function capturing the
            // inout group): a fixed window of workers, refilled as
            // each tile finishes.
            while nextIndex < min(Self.downloadConcurrency, total),
                  !Task.isCancelled {
                let tile = tiles[nextIndex]
                nextIndex += 1
                group.addTask { [self] in
                    await self.downloadOne(tile: tile, areaId: areaId)
                }
            }
            while let outcome = await group.next() {
                switch outcome {
                case .downloaded(let n):
                    downloaded += 1
                    bytes += n
                    done += 1
                case .copied(let n):
                    copied += 1
                    bytes += n
                    done += 1
                case .failed:
                    failed += 1
                    done += 1
                case .skipped:
                    break
                }
                progress?(done, total, bytes)
                if nextIndex < total, !Task.isCancelled {
                    let tile = tiles[nextIndex]
                    nextIndex += 1
                    group.addTask { [self] in
                        await self.downloadOne(tile: tile, areaId: areaId)
                    }
                }
            }
        }

        let size = listAreas().first { $0.id == areaId }?.sizeBytes ?? bytes
        return DownloadResult(areaId: areaId, total: total,
                              downloaded: downloaded, copiedExisting: copied,
                              failed: failed,
                              cancelled: done < total,
                              sizeBytes: size)
    }

    private func downloadOne(tile: TileRef, areaId: String) async -> TileOutcome {
        if Task.isCancelled { return .skipped }
        let urlString = tile.url
        // Already copied into this area (duplicate tile in the plan):
        // skip via the O(1) index, never a directory scan per tile.
        if indexHasAreaTile(areaId: areaId,
                            hash: Self.keyForURL(urlString)) {
            return .copied(bytes: 0)
        }
        if let existing = cachedEntry(forRemoteURL: urlString) {
            return putAreaTile(areaId: areaId, urlString: urlString,
                               data: existing.data,
                               contentType: existing.contentType)
                ? .copied(bytes: Int64(existing.data.count))
                : .failed
        }
        guard let url = URL(string: urlString),
              Self.isAllowedRemoteURL(url) else { return .failed }
        // One retry on network error / HTTP 5xx (Android).
        var fetched: Fetched?
        for attempt in 0...1 {
            if Task.isCancelled { return .skipped }
            fetched = await fetch(url: url)
            if let fetched {
                if fetched.status == 200 || fetched.status == 404
                    || fetched.status < 500 {
                    break
                }
            }
            if attempt == 0 {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        // Moderate rate per worker, as Android.
        try? await Task.sleep(
            nanoseconds: UInt64(Self.pauseMsPerFetch) * 1_000_000)
        if Task.isCancelled { return .skipped }
        guard let fetched, fetched.status == 200, let data = fetched.data
        else { return .failed }
        return putAreaTile(areaId: areaId, urlString: urlString, data: data,
                           contentType: fetched.contentType
                               ?? tile.source.contentType)
            ? .downloaded(bytes: Int64(data.count))
            : .failed
    }
}
