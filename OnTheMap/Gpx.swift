import Foundation

// MARK: - GPX import/export (port of GpxImport.java / GpxExport.java)
//
// Import mirrors Android semantics:
//   * geometry kind preference: trkpt, else rtept, else wpt;
//   * separate trkseg / rte stay separate polylines;
//   * a time/distance jump inside one segment (GPS outage in the
//     original recording) also breaks the polyline, cadence-aware so
//     a sparsely sampled recording does not shatter; planned rtept
//     are never split on distance alone;
//   * polylines with fewer than 2 points are dropped;
//   * wpt with a name/description (or our alhamapa extension) are
//     returned as waypoints; a bare wpt is geometry only.
// Differences from Android: parsing uses Foundation XMLParser
// instead of regexes, so it is namespace-agnostic (prefixed tags
// like <gpx:trkpt> work) and entity/CDATA handling is exact. A
// malformed file returns the points collected before the error when
// they already form a usable trail (partial, like Android's regex
// scan), and nil when nothing usable was found. Android returns an
// empty result object instead of nil; nil is the failure signal here.
//
// Export mirrors Android GpxExport: GPX 1.1, metadata name, wpt for
// route/key points (name, desc, sym Star, alhamapa extensions for
// question/answer/source when present), trk/trkseg/trkpt with ele
// when known. Recording export mirrors TrackRecorder.toGpx (ele and
// UTC time per point, one trkseg per continuous segment).

enum Gpx {
    /// A named point from a <wpt>, or a key point to export as one.
    /// question/answer/sourceUrl ride in the alhamapa extensions
    /// namespace, exactly as Android, so a file exported here (or on
    /// Android) restores the full key-point card on re-import.
    struct Waypoint: Sendable, Hashable {
        var name: String = ""
        var coord: Coord
        var ele: Double? = nil
        var description: String = ""
        var question: String = ""
        var answer: String = ""
        var sourceUrl: String = ""
    }

    struct Parsed: Sendable {
        /// metadata name, else first trk/rte name, else nil.
        var name: String? = nil
        var polylines: [[Coord]] = []
        /// Same shape as polylines; nil = elevation unknown.
        var elevations: [[Double?]] = []
        var waypoints: [Waypoint] = []
        var pointCount: Int { polylines.reduce(0) { $0 + $1.count } }
    }

    // MARK: Import

    /// Parse GPX text. Nil when no usable geometry (fewer than one
    /// polyline of 2+ points) could be read.
    static func parse(_ text: String) -> Parsed? {
        guard let data = text.data(using: .utf8), !data.isEmpty
        else { return nil }
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        _ = parser.parse() // partial results are used on error, see above
        return collector.result()
    }

    // MARK: Export: trail + points

    /// GPX 1.1 for a trail with its route points and key points.
    /// Route points become plain named wpt (name omitted when empty);
    /// key points become wpt with desc/sym/extensions as Android.
    static func export(trailName: String,
                       polylines: [[Coord]],
                       elevations: [[Double?]],
                       routePoints: [RoutePoint],
                       keyPoints: [Waypoint]) -> String {
        var sb = header()
        sb += "<metadata><name>\(escapeXml(trailName))</name></metadata>\n"
        for point in routePoints {
            sb += String(format: "<wpt lat=\"%.7f\" lon=\"%.7f\">",
                         point.lat, point.lon)
            if !point.name.isEmpty {
                sb += "<name>\(escapeXml(point.name))</name>"
            }
            sb += "</wpt>\n"
        }
        for key in keyPoints {
            sb += String(format: "<wpt lat=\"%.7f\" lon=\"%.7f\">",
                         key.coord.lat, key.coord.lon)
            if let ele = key.ele, ele.isFinite {
                sb += String(format: "<ele>%.1f</ele>", ele)
            }
            if !key.name.isEmpty {
                sb += "<name>\(escapeXml(key.name))</name>"
            }
            if !key.description.isEmpty {
                sb += "<desc>\(escapeXml(key.description))</desc>"
            }
            sb += "<sym>Star</sym>"
            if !key.question.isEmpty || !key.answer.isEmpty
                || !key.sourceUrl.isEmpty {
                sb += "<extensions>"
                if !key.question.isEmpty {
                    sb += "<alhamapa:question>\(escapeXml(key.question))"
                        + "</alhamapa:question>"
                }
                if !key.answer.isEmpty {
                    sb += "<alhamapa:answer>\(escapeXml(key.answer))"
                        + "</alhamapa:answer>"
                }
                if !key.sourceUrl.isEmpty {
                    sb += "<alhamapa:source>\(escapeXml(key.sourceUrl))"
                        + "</alhamapa:source>"
                }
                sb += "</extensions>"
            }
            sb += "</wpt>\n"
        }
        sb += "<trk><name>\(escapeXml(trailName))</name>\n"
        for (segmentIndex, pts) in polylines.enumerated() where pts.count >= 2 {
            sb += "<trkseg>\n"
            for (pointIndex, point) in pts.enumerated() {
                sb += String(format: "<trkpt lat=\"%.7f\" lon=\"%.7f\">",
                             point.lat, point.lon)
                if segmentIndex < elevations.count,
                   pointIndex < elevations[segmentIndex].count,
                   let ele = elevations[segmentIndex][pointIndex],
                   ele.isFinite {
                    sb += String(format: "<ele>%.1f</ele>", ele)
                }
                sb += "</trkpt>\n"
            }
            sb += "</trkseg>\n"
        }
        sb += "</trk>\n</gpx>\n"
        return sb
    }

    // MARK: Export: recording

    /// GPX 1.1 for a recording: one trkseg per continuous segment
    /// (gap-split by TrackRecorder.segments), ele and UTC time per
    /// point, no invented points across a gap. Mirrors Android
    /// TrackRecorder.toGpx.
    static func exportRecording(name: String,
                                segments: [[RecordedFix]]) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(secondsFromGMT: 0)
        var sb = header()
        sb += "<metadata><name>\(escapeXml(name))</name>"
        if let first = segments.first?.first {
            sb += "<time>\(iso.string(from: first.time))</time>"
        }
        sb += "</metadata>\n<trk><name>\(escapeXml(name))</name>\n"
        let usable = segments.filter { !$0.isEmpty }
        let toWrite: [[RecordedFix]] = usable.isEmpty ? [[]] : usable
        for segment in toWrite {
            sb += "<trkseg>\n"
            for fix in segment {
                sb += String(format: "<trkpt lat=\"%.7f\" lon=\"%.7f\">",
                             fix.lat, fix.lon)
                if let ele = fix.ele, ele.isFinite {
                    sb += String(format: "<ele>%.1f</ele>", ele)
                }
                sb += "<time>\(iso.string(from: fix.time))</time>"
                sb += "</trkpt>\n"
            }
            sb += "</trkseg>\n"
        }
        sb += "</trk>\n</gpx>\n"
        return sb
    }

    private static func header() -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            + "<gpx version=\"1.1\" creator=\"על המפה\""
            + " xmlns=\"http://www.topografix.com/GPX/1/1\""
            + " xmlns:alhamapa=\"https://alhamapa.example/gpx/1\">\n"
    }

    /// Escape &, <, >, " (Android escapeXml) and drop characters
    /// that are illegal in XML 1.0 (control chars other than
    /// tab/newline/carriage-return), which a typed name could hold.
    static func escapeXml(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                if scalar.value >= 0x20 {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    // MARK: Gap splitting (Android GpxImport.isJump)

    /// A leg this long in a timestamp-less track is a gap, not a
    /// walked straight line.
    static let noTimeGapM = 1000.0

    struct RawPoint {
        var coord: Coord
        var ele: Double? = nil
        var time: Date? = nil
    }

    /// Lower-quartile sampling interval of a segment, seconds.
    /// One outage must not inflate the cadence (Android medianDtMs,
    /// which despite the name takes the lower quartile).
    static func cadenceSec(_ pts: [RawPoint]) -> Double {
        var dts: [Double] = []
        guard pts.count >= 2 else { return 0 }
        for i in 1..<pts.count {
            if let a = pts[i - 1].time, let b = pts[i].time {
                let dt = b.timeIntervalSince(a)
                if dt > 0 { dts.append(dt) }
            }
        }
        guard !dts.isEmpty else { return 0 }
        dts.sort()
        return dts[dts.count / 4]
    }

    /// Time/distance jump inside one segment = GPS gap.
    static func isJump(_ a: RawPoint, _ b: RawPoint,
                       kind: String, cadenceSec: Double) -> Bool {
        let moved = TrailMath.haversineM(a.coord, b.coord)
        if let aTime = a.time, let bTime = b.time {
            let dtSec = max(0, bTime.timeIntervalSince(aTime))
            // Physically implausible leg: always a gap.
            if moved > 150 && moved > 60 + 5 * dtSec { return true }
            // Silence far beyond the file's own cadence while
            // moving: an outage in a densely sampled recording.
            let silenceSec = max(TrackRecorder.gapTimeSec, cadenceSec * 3)
            return dtSec > silenceSec && moved > TrackRecorder.gapMinMoveM
        }
        // No timestamps: only a recorded track's very long leg is a
        // gap; planned rtept/wpt are sparse on purpose.
        return kind == "trkpt" && moved > noTimeGapM
    }

    /// Split one raw segment at jumps; drop pieces under 2 points.
    static func splitSegment(_ pts: [RawPoint], kind: String) -> [[RawPoint]] {
        let cadence = cadenceSec(pts)
        var segments: [[RawPoint]] = []
        var current: [RawPoint] = []
        for point in pts {
            if let last = current.last,
               isJump(last, point, kind: kind, cadenceSec: cadence) {
                if current.count >= 2 { segments.append(current) }
                current = []
            }
            current.append(point)
        }
        if current.count >= 2 { segments.append(current) }
        return segments
    }

    /// ISO-8601 timestamps as written by GPX exporters:
    /// yyyy-MM-dd'T'HH:mm:ss[.fraction][Z|+HH:MM|-HHMM|+HH].
    /// No timezone designator reads as UTC (Android pins UTC too).
    /// Parsed by hand: creating a date formatter per point is far
    /// too slow on a large track file.
    static func parseTime(_ text: String) -> Date? {
        let chars = Array(text.trimmingCharacters(
            in: .whitespacesAndNewlines))
        guard chars.count >= 19,
              chars[4] == "-", chars[7] == "-",
              chars[10] == "T" || chars[10] == " ",
              chars[13] == ":", chars[16] == ":" else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                guard let digit = chars[index].wholeNumberValue,
                      chars[index].isASCII else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7),
              let day = number(8..<10), let hour = number(11..<13),
              let minute = number(14..<16), let second = number(17..<19),
              (1...12).contains(month), (1...31).contains(day),
              hour < 24, minute < 60, second <= 60 else { return nil }

        var index = 19
        var fraction = 0.0
        if index < chars.count, chars[index] == "." {
            index += 1
            var scale = 0.1
            var digits = 0
            while index < chars.count,
                  let digit = chars[index].wholeNumberValue,
                  chars[index].isASCII {
                fraction += Double(digit) * scale
                scale /= 10
                digits += 1
                index += 1
            }
            guard digits > 0 else { return nil }
        }
        var offsetSec = 0
        if index < chars.count {
            if chars[index] == "Z" || chars[index] == "z" {
                index += 1
            } else if chars[index] == "+" || chars[index] == "-" {
                let sign = chars[index] == "-" ? -1 : 1
                index += 1
                let rest = chars.count - index
                let offsetHour: Int?
                let offsetMinute: Int?
                if rest == 5, chars[index + 2] == ":" {
                    offsetHour = number(index..<(index + 2))
                    offsetMinute = number((index + 3)..<(index + 5))
                    index += 5
                } else if rest == 4 {
                    offsetHour = number(index..<(index + 2))
                    offsetMinute = number((index + 2)..<(index + 4))
                    index += 4
                } else if rest == 2 {
                    offsetHour = number(index..<(index + 2))
                    offsetMinute = 0
                    index += 2
                } else {
                    return nil
                }
                guard let offsetHour, let offsetMinute,
                      offsetHour <= 14, offsetMinute < 60 else { return nil }
                offsetSec = sign * (offsetHour * 3600 + offsetMinute * 60)
            } else {
                return nil
            }
        }
        guard index == chars.count else { return nil }
        // Days from civil date (Howard Hinnant's algorithm), so no
        // calendar/timezone state is involved.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let monthPrime = (month + 9) % 12
        let dayOfYear = (153 * monthPrime + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4
            - yearOfEra / 100 + dayOfYear
        let days = era * 146097 + dayOfEra - 719468
        let epoch = Double(((days * 24 + hour) * 60 + minute) * 60
                           + second - offsetSec) + fraction
        return Date(timeIntervalSince1970: epoch)
    }
}

// MARK: - XMLParser collector

/// Synchronous, single-use delegate: created, run and read on the
/// caller's thread inside Gpx.parse, never shared. Element names are
/// matched by local name (any prefix stripped), so default-namespace,
/// prefixed and namespace-less GPX all parse the same.
private final class Collector: NSObject, XMLParserDelegate {
    private var metadataName: String? = nil
    private var trackName: String? = nil
    private var routeName: String? = nil

    private var trackSegments: [[Gpx.RawPoint]] = []
    private var routeSegments: [[Gpx.RawPoint]] = []
    private var waypoints: [Gpx.Waypoint] = []
    private var bareWaypoints: [Gpx.RawPoint] = []

    /// Element stack (local names).
    private var stack: [String] = []
    /// Text of the innermost element being read.
    private var text = ""
    /// Point under construction (trkpt/rtept/wpt), with its kind.
    private var currentKind: String? = nil
    private var currentPoint: Gpx.RawPoint? = nil
    private var currentWaypoint: Gpx.Waypoint? = nil
    /// Set when the next point must open a new segment: at the
    /// start, and after </trkseg> / </rte>. Points outside any
    /// segment element (invalid but seen in the wild) share one
    /// implicit segment until a real segment boundary.
    private var needTrackSegment = true
    private var needRouteSegment = true

    private static func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        let name = Self.localName(elementName)
        stack.append(name)
        text = ""
        switch name {
        case "trkseg":
            needTrackSegment = false
            trackSegments.append([])
        case "rte":
            needRouteSegment = false
            routeSegments.append([])
        case "trkpt", "rtept", "wpt":
            currentKind = name
            if let lat = attributeDict["lat"].flatMap(Double.init),
               let lon = attributeDict["lon"].flatMap(Double.init),
               abs(lat) <= 90, abs(lon) <= 180 {
                currentPoint = Gpx.RawPoint(coord: Coord(lat: lat, lon: lon))
                if name == "wpt" {
                    currentWaypoint = Gpx.Waypoint(
                        coord: Coord(lat: lat, lon: lon))
                }
            } else {
                currentPoint = nil
                currentWaypoint = nil
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let string = String(data: CDATABlock, encoding: .utf8) {
            text += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = Self.localName(elementName)
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        // Parent context, before popping this element.
        let parent = stack.count >= 2 ? stack[stack.count - 2] : nil
        if !stack.isEmpty { stack.removeLast() }

        switch name {
        case "name":
            if currentKind == "wpt" {
                currentWaypoint?.name = value
            } else if parent == "metadata", metadataName == nil,
                      !value.isEmpty {
                metadataName = value
            } else if parent == "trk", trackName == nil, !value.isEmpty {
                trackName = value
            } else if parent == "rte", routeName == nil, !value.isEmpty {
                routeName = value
            }
        case "desc":
            if currentKind == "wpt" { currentWaypoint?.description = value }
        case "question":
            if currentKind == "wpt" { currentWaypoint?.question = value }
        case "answer":
            if currentKind == "wpt" { currentWaypoint?.answer = value }
        case "source":
            if currentKind == "wpt" { currentWaypoint?.sourceUrl = value }
        case "ele":
            if currentPoint != nil {
                currentPoint?.ele = Double(value)
                if currentKind == "wpt" {
                    currentWaypoint?.ele = Double(value)
                }
            }
        case "time":
            if currentPoint != nil, currentKind != "wpt" {
                currentPoint?.time = Gpx.parseTime(value)
            }
        case "trkpt":
            if let point = currentPoint {
                if needTrackSegment || trackSegments.isEmpty {
                    trackSegments.append([])
                    needTrackSegment = false
                }
                trackSegments[trackSegments.count - 1].append(point)
            }
            currentKind = nil
            currentPoint = nil
        case "rtept":
            if let point = currentPoint {
                if needRouteSegment || routeSegments.isEmpty {
                    routeSegments.append([])
                    needRouteSegment = false
                }
                routeSegments[routeSegments.count - 1].append(point)
            }
            currentKind = nil
            currentPoint = nil
        case "wpt":
            if let point = currentPoint {
                bareWaypoints.append(point)
                if let waypoint = currentWaypoint,
                   !waypoint.name.isEmpty
                    || !waypoint.description.isEmpty
                    || !waypoint.question.isEmpty
                    || !waypoint.answer.isEmpty
                    || !waypoint.sourceUrl.isEmpty {
                    waypoints.append(waypoint)
                }
            }
            currentKind = nil
            currentPoint = nil
            currentWaypoint = nil
        case "trkseg":
            needTrackSegment = true
        case "rte":
            needRouteSegment = true
        default:
            break
        }
    }

    func result() -> Gpx.Parsed? {
        let kind: String
        let rawSegments: [[Gpx.RawPoint]]
        if trackSegments.contains(where: { !$0.isEmpty }) {
            kind = "trkpt"
            rawSegments = trackSegments
        } else if routeSegments.contains(where: { !$0.isEmpty }) {
            kind = "rtept"
            rawSegments = routeSegments
        } else if !bareWaypoints.isEmpty {
            kind = "wpt"
            rawSegments = [bareWaypoints]
        } else {
            return nil
        }
        var parsed = Gpx.Parsed()
        parsed.name = metadataName ?? trackName ?? routeName
        for segment in rawSegments where segment.count >= 2 {
            for piece in Gpx.splitSegment(segment, kind: kind) {
                parsed.polylines.append(piece.map { $0.coord })
                parsed.elevations.append(piece.map { $0.ele })
            }
        }
        guard !parsed.polylines.isEmpty else { return nil }
        parsed.waypoints = waypoints
        return parsed
    }
}
