import Foundation
import SwiftUI

// MARK: - Elevation profile (Phase 2a, port of Android
// RouteEngine.buildSamples + ElevationProfileView, v2.17)
//
// Sampling mirrors Android exactly: one sample every ~100 m along the
// route (bins = ceil(total/100), sample i at min(total, i*100), so
// both ends are always sampled), raw elevation interpolated linearly
// between path vertices, then smoothed with a 3-sample moving average
// (~300 m window — DEM noise would otherwise inflate ascent/descent
// badly). Ascent/descent are the sums of the smoothed sample diffs,
// as Android ascentDescentFrom(0).
//
// With a defined route only that segment is sampled, along the route
// path. A route vertex that is an original geometry point takes that
// point's elevation directly (exact lookup — route nodes are geometry
// points); the two projections and any other vertex interpolate
// between the nearest segment's endpoint elevations. Without a route
// the whole trail is sampled by walking its polylines in order;
// elevation comes from the aligned per-point elevations and the gap
// between polylines adds no distance (the geometry is multi-polyline
// as mapped, gaps are not bridged). Samples whose raw elevation is
// unknown are omitted rather than invented.

struct ElevationSample: Identifiable, Hashable, Codable, Sendable {
    var distanceM: Double
    var elevationM: Double
    var id: Double { distanceM }
}

enum ElevationBuilder {
    /// Android RouteEngine.BIN_M.
    static let binM = 100.0

    /// Smoothed ~100 m samples. Empty when the trail has no aligned
    /// elevation data or the route/trail has no length.
    static func samples(geometry: TrailGeometry,
                        route: ComputedRoute?) -> [ElevationSample] {
        if let route, route.totalM > 0 {
            return routeSamples(geometry: geometry, route: route)
        }
        return wholeTrailSamples(geometry: geometry)
    }

    /// Ascent/descent/min/max over smoothed samples. All zero for an
    /// empty sample list (check `samples.isEmpty` for "no data").
    static func stats(
        _ samples: [ElevationSample]
    ) -> (ascentM: Double, descentM: Double, minM: Double, maxM: Double) {
        guard let first = samples.first else { return (0, 0, 0, 0) }
        var ascent = 0.0, descent = 0.0
        var minM = first.elevationM, maxM = first.elevationM
        for i in 1..<samples.count {
            let d = samples[i].elevationM - samples[i - 1].elevationM
            if d > 0 { ascent += d } else { descent -= d }
            minM = min(minM, samples[i].elevationM)
            maxM = max(maxM, samples[i].elevationM)
        }
        return (ascent, descent, minM, maxM)
    }

    /// Interpolated elevation at an along-route distance (for a scrub
    /// cursor / current-position readout). Nil with no samples.
    static func elevationM(at distanceM: Double,
                           in samples: [ElevationSample]) -> Double? {
        guard let first = samples.first, let last = samples.last
        else { return nil }
        if distanceM <= first.distanceM { return first.elevationM }
        if distanceM >= last.distanceM { return last.elevationM }
        var lo = 0, hi = samples.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if samples[mid].distanceM <= distanceM { lo = mid }
            else { hi = mid - 1 }
        }
        let a = samples[lo], b = samples[lo + 1]
        let span = b.distanceM - a.distanceM
        let f = span > 0 ? (distanceM - a.distanceM) / span : 0
        return a.elevationM + (b.elevationM - a.elevationM) * f
    }

    // MARK: Sampling internals

    /// Bin + smooth a vertex series (cumulative distance, elevation)
    /// spanning 0...totalM. This is Android buildSamples/eleOnPath.
    private static func binnedSamples(
        vertices: [(cumM: Double, eleM: Double?)],
        totalM: Double
    ) -> [ElevationSample] {
        guard totalM > 0, vertices.count >= 2 else { return [] }
        let bins = max(1, Int(ceil(totalM / binM)))
        var raw: [Double?] = []
        raw.reserveCapacity(bins + 1)
        var vi = 0
        for i in 0...bins {
            let d = min(totalM, Double(i) * binM)
            while vi + 1 < vertices.count && vertices[vi + 1].cumM <= d {
                vi += 1
            }
            if vi + 1 >= vertices.count {
                raw.append(vertices[vertices.count - 1].eleM)
            } else if let a = vertices[vi].eleM,
                      let b = vertices[vi + 1].eleM {
                let span = vertices[vi + 1].cumM - vertices[vi].cumM
                let f = span > 0 ? (d - vertices[vi].cumM) / span : 0
                raw.append(a + (b - a) * f)
            } else {
                raw.append(nil)
            }
        }
        // 3-sample moving average; unknown neighbours are skipped,
        // an unknown centre sample stays unknown (Android NaN).
        var out: [ElevationSample] = []
        out.reserveCapacity(raw.count)
        for i in raw.indices {
            guard raw[i] != nil else { continue }
            var sum = 0.0, count = 0
            for j in max(0, i - 1)...min(raw.count - 1, i + 1) {
                if let e = raw[j] { sum += e; count += 1 }
            }
            guard count > 0 else { continue }
            out.append(ElevationSample(
                distanceM: min(totalM, Double(i) * binM),
                elevationM: sum / Double(count)))
        }
        // No elevation anywhere (e.g. a GPX without ele): say so with
        // an empty list instead of a flat invented profile. A single
        // surviving sample is not a profile either.
        return out.count >= 2 ? out : []
    }

    private static func routeSamples(
        geometry: TrailGeometry, route: ComputedRoute
    ) -> [ElevationSample] {
        let coords = route.path.coords
        let cumM = route.path.cumM
        guard coords.count >= 2, cumM.count == coords.count else {
            return []
        }
        // Exact elevation for original geometry points (route nodes).
        // First occurrence wins when polylines share an endpoint.
        var eleByCoord: [Coord: Double] = [:]
        for (pi, pts) in geometry.polylines.enumerated() {
            guard pi < geometry.elevations.count else { break }
            let eles = geometry.elevations[pi]
            for (i, p) in pts.enumerated() where i < eles.count {
                if let e = eles[i], eleByCoord[p] == nil {
                    eleByCoord[p] = e
                }
            }
        }
        let vertices: [(cumM: Double, eleM: Double?)] =
            coords.enumerated().map { i, coord in
                (cumM[i], eleByCoord[coord]
                    ?? interpolatedElevation(of: coord, geometry: geometry))
            }
        return binnedSamples(vertices: vertices, totalM: route.totalM)
    }

    /// Elevation of an off-vertex point (a route projection):
    /// interpolate between the nearest segment's endpoint elevations
    /// by the projection parameter; one known end is used as-is.
    private static func interpolatedElevation(
        of coord: Coord, geometry: TrailGeometry
    ) -> Double? {
        let near = geometry.nearest(to: coord)
        guard near.isValid,
              near.polyIdx < geometry.elevations.count else { return nil }
        let eles = geometry.elevations[near.polyIdx]
        guard near.segIdx + 1 < eles.count else { return nil }
        switch (eles[near.segIdx], eles[near.segIdx + 1]) {
        case let (a?, b?): return a + (b - a) * near.t
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }

    private static func wholeTrailSamples(
        geometry: TrailGeometry
    ) -> [ElevationSample] {
        var vertices: [(cumM: Double, eleM: Double?)] = []
        var cum = 0.0
        for (pi, pts) in geometry.polylines.enumerated() {
            let eles = pi < geometry.elevations.count
                ? geometry.elevations[pi] : []
            for (i, p) in pts.enumerated() {
                if i > 0 {
                    cum += TrailMath.haversineM(pts[i - 1], p)
                }
                vertices.append(
                    (cum, i < eles.count ? eles[i] : nil))
            }
        }
        return binnedSamples(vertices: vertices, totalM: cum)
    }
}

// MARK: - Profile view

/// Filled elevation profile with min/max labels, start/end labels and
/// an optional current-position marker. The distance axis follows the
/// layout direction: in Hebrew (RTL) the start is on the right and
/// distance grows right-to-left, matching Android; in English the
/// start is on the left. The caller frames the view; it keeps a
/// minimum height so the empty state matches the profile height.
struct ElevationProfileView: View {
    var samples: [ElevationSample]
    var totalM: Double
    var currentProgressM: Double? = nil
    var startLabel: String
    var endLabel: String

    @Environment(\.layoutDirection) private var layoutDirection

    // Android ElevationProfileView colours.
    private static let lineColor = Color(
        red: 46.0 / 255.0, green: 125.0 / 255.0, blue: 50.0 / 255.0)
    private static let currentColor = Color(
        red: 26.0 / 255.0, green: 115.0 / 255.0, blue: 232.0 / 255.0)

    var body: some View {
        if samples.count < 2 || totalM <= 0 {
            Text(L10n.t("אין נתוני גובה למסלול הזה",
                        "No elevation data for this route"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 96)
                .accessibilityLabel(
                    L10n.t("אין נתוני גובה", "No elevation data"))
        } else {
            VStack(spacing: 2) {
                profileCanvas
                HStack(spacing: 8) {
                    Text(startLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(endLabel)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            .frame(minHeight: 96)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText)
        }
    }

    private var accessibilityText: String {
        let s = ElevationBuilder.stats(samples)
        func metres(_ v: Double) -> String {
            L10n.isolate(String(Int(v.rounded())))
                + " " + L10n.metresShort
        }
        return L10n.t("פרופיל גובה", "Elevation profile")
            + ", " + L10n.t("עלייה", "ascent") + " "
            + metres(s.ascentM)
            + ", " + L10n.t("ירידה", "descent") + " "
            + metres(s.descentM)
    }

    private var profileCanvas: some View {
        let stats = ElevationBuilder.stats(samples)
        // Android: pad a near-flat profile to a 20 m range so the
        // line does not hug an edge.
        var minM = stats.minM, maxM = stats.maxM
        if maxM - minM < 20 {
            let mid = (maxM + minM) / 2
            minM = mid - 10
            maxM = mid + 10
        }
        let rtl = layoutDirection == .rightToLeft
        return Canvas { context, size in
            let padX = 8.0, padTop = 14.0, padBottom = 8.0
            let width = max(1, size.width - 2 * padX)
            let height = max(1, size.height - padTop - padBottom)
            let bottom = padTop + height
            func point(distanceM: Double, elevationM: Double) -> CGPoint {
                let f = min(1, max(0, distanceM / totalM))
                let x = padX + (rtl ? 1 - f : f) * width
                let y = bottom
                    - (elevationM - minM) / (maxM - minM) * height
                return CGPoint(x: x, y: y)
            }
            var line = Path()
            var fill = Path()
            for (i, sample) in samples.enumerated() {
                let p = point(distanceM: sample.distanceM,
                              elevationM: sample.elevationM)
                if i == 0 {
                    line.move(to: p)
                    fill.move(to: CGPoint(x: p.x, y: bottom))
                    fill.addLine(to: p)
                } else {
                    line.addLine(to: p)
                    fill.addLine(to: p)
                }
            }
            let endX = point(distanceM: totalM,
                             elevationM: minM).x
            fill.addLine(to: CGPoint(x: endX, y: bottom))
            fill.closeSubpath()
            context.fill(fill, with: .color(Self.lineColor.opacity(0.2)))
            context.stroke(
                line, with: .color(Self.lineColor),
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round,
                                   lineJoin: .round))
            if let progress = currentProgressM,
               let ele = ElevationBuilder.elevationM(
                at: progress, in: samples) {
                let p = point(
                    distanceM: min(totalM, max(0, progress)),
                    elevationM: ele)
                let outer = CGRect(x: p.x - 6, y: p.y - 6,
                                   width: 12, height: 12)
                let inner = CGRect(x: p.x - 2.5, y: p.y - 2.5,
                                   width: 5, height: 5)
                context.fill(Path(ellipseIn: outer),
                             with: .color(Self.currentColor))
                context.fill(Path(ellipseIn: inner),
                             with: .color(.white))
            }
        }
        .frame(minHeight: 72)
        .overlay(alignment: .topLeading) {
            elevationLabel(stats.maxM)
        }
        .overlay(alignment: .bottomTrailing) {
            elevationLabel(stats.minM)
        }
    }

    private func elevationLabel(_ metres: Double) -> some View {
        Text(L10n.isolate(String(Int(metres.rounded())))
             + " " + L10n.metresShort)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .fixedSize()
    }
}
