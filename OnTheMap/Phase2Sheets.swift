import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    static var gpxType: UTType {
        UTType(importedAs: "com.topografix.gpx")
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url],
                                 applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController,
                                context: Context) {}
}

/// Shared sheet header (same look as ContentView's).
struct Phase2Header: View {
    let title: String
    let systemImage: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Palette.onTint)
                .frame(width: 42, height: 42)
                .background(Palette.tint, in: Circle())
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 40, height: 40)
                    .background(Palette.tint,
                                in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityLabel(L10n.close)
        }
    }
}

private func phase2Button(_ title: String, systemImage: String? = nil,
                          filled: Bool = true,
                          action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Group {
            if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
        .font(.body.bold())
        .foregroundStyle(filled ? .white : Palette.onTint)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .background(filled ? Palette.green : Palette.tint,
                    in: RoundedRectangle(cornerRadius: 14))
    }
}

private func colorFromHex(_ hex: String) -> Color {
    var value: UInt64 = 0
    let cleaned = hex.replacingOccurrences(of: "#", with: "")
    Scanner(string: cleaned).scanHexInt64(&value)
    return Color(red: Double((value >> 16) & 0xFF) / 255,
                 green: Double((value >> 8) & 0xFF) / 255,
                 blue: Double(value & 0xFF) / 255)
}

private func formatBytes(_ bytes: Int64) -> String {
    let mb = Double(bytes) / 1_000_000
    if mb < 1 {
        return L10n.isolate(String(format: "%.0f", Double(bytes) / 1000))
            + " KB"
    }
    return L10n.isolate(String(format: "%.1f", mb)) + " MB"
}

private func formatDuration(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    let h = total / 3600, m = (total % 3600) / 60
    if h > 0 {
        return L10n.isolate("\(h):" + String(format: "%02d", m))
    }
    return L10n.isolate("\(m)") + " " + L10n.minutesShort
}

private func formatDate(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: L10n.isHebrew ? "he_IL" : "en_US")
    f.dateStyle = .medium
    f.timeStyle = .short
    return f.string(from: date)
}

// MARK: - Library trails (inside the trail library sheet)

struct LibraryTrailsSection: View {
    @EnvironmentObject private var model: AppModel
    // Import/share presentations are owned here, inside the library
    // sheet that triggers them. In v0.2.0 they hung off the root
    // view and SwiftUI never presented them over the open sheet.
    @State private var showImporter = false
    @State private var importName = ""
    @State private var shareItem: ShareItem?
    @State private var renameTarget: LibraryTrail?
    @State private var renameText = ""
    @State private var deleteTarget: LibraryTrail?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(Palette.divider)
            Text(L10n.t("השבילים שלי", "My trails"))
                .font(.headline)
                .foregroundStyle(Palette.text)
                .alert(L10n.t("GPX", "GPX"),
                       isPresented: Binding(
                           get: { model.gpxErrorMessage != nil },
                           set: { if !$0 { model.gpxErrorMessage = nil } })) {
                    Button(L10n.t("אישור", "OK"), role: .cancel) {
                        model.gpxErrorMessage = nil
                    }
                } message: {
                    Text(model.gpxErrorMessage ?? "")
                }
            if model.library.trails.isEmpty {
                Text(L10n.t("עדיין אין שבילים מיובאים או מוקלטים.",
                            "No imported or recorded trails yet."))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
            }
            ForEach(model.library.trails) { lib in
                libraryRow(lib)
            }
            HStack(spacing: 8) {
                phase2Button(L10n.t("הוסף מקובץ GPX", "Add from GPX file"),
                             systemImage: "square.and.arrow.down") {
                    showImporter = true
                }
                phase2Button(L10n.t("ייצוא GPX", "Export GPX"),
                             systemImage: "square.and.arrow.up",
                             filled: false) {
                    if let url = model.makeTrailExportFile() {
                        shareItem = ShareItem(url: url)
                    }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.gpxType, .xml, .data],
                          allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first,
                       model.stageGpxImport(url: url) {
                        importName = model.pendingImport?.suggestedName ?? ""
                    }
                case .failure(let error):
                    // Cancelling the picker is not an error.
                    if (error as? CocoaError)?.code != .userCancelled {
                        model.gpxErrorMessage = L10n.t(
                            "לא הצלחתי לפתוח את הקובץ שנבחר.",
                            "Could not open the selected file.")
                    }
                }
            }
            .alert(L10n.t("שם השביל המיובא", "Imported trail name"),
                   isPresented: Binding(
                       get: { model.pendingImport != nil },
                       set: { if !$0 { model.cancelGpxImport() } })) {
                TextField(L10n.t("שם", "Name"), text: $importName)
                Button(L10n.t("ייבא", "Import")) {
                    model.confirmGpxImport(name: importName)
                }
                Button(L10n.cancel, role: .cancel) {
                    model.cancelGpxImport()
                }
            }
            Text(L10n.t("צבע השביל הפעיל", "Active trail colour"))
                .font(.subheadline.bold())
                .foregroundStyle(Palette.text)
                .sheet(item: $shareItem) { item in
                    ShareSheet(url: item.url)
                }
            HStack(spacing: 8) {
                ForEach(Array(TrailColors.palette.enumerated()),
                        id: \.offset) { index, hex in
                    Button {
                        model.setTrailColor(hex)
                    } label: {
                        Circle()
                            .fill(colorFromHex(hex))
                            .frame(width: 30, height: 30)
                            .overlay(Circle().stroke(
                                model.trailColorHex == hex
                                    ? Palette.text : .clear,
                                lineWidth: 3))
                    }
                    .accessibilityLabel(L10n.isHebrew
                        && index < TrailColors.namesHe.count
                        ? TrailColors.namesHe[index] : hex)
                }
            }
        }
        .alert(L10n.t("שם השביל", "Trail name"),
               isPresented: Binding(
                   get: { renameTarget != nil },
                   set: { if !$0 { renameTarget = nil } })) {
            TextField(L10n.t("שם", "Name"), text: $renameText)
            Button(L10n.t("שמור", "Save")) {
                if let target = renameTarget {
                    model.renameLibraryTrail(id: target.id,
                                             name: renameText)
                }
                renameTarget = nil
            }
            Button(L10n.cancel, role: .cancel) { renameTarget = nil }
        }
        .confirmationDialog(
            L10n.t("למחוק את השביל?", "Delete this trail?"),
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible) {
            Button(L10n.delete, role: .destructive) {
                if let target = deleteTarget {
                    model.deleteLibraryTrail(id: target.id)
                }
                deleteTarget = nil
            }
            Button(L10n.cancel, role: .cancel) { deleteTarget = nil }
        }
    }

    private func libraryRow(_ lib: LibraryTrail) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(colorFromHex(lib.colorHex))
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(lib.name
                     + (lib.id == model.activeTrailId ? " ✓" : ""))
                    .font(.body.bold())
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text((lib.source == .gpx
                        ? L10n.t("מסלול GPX מיובא", "Imported GPX route")
                        : L10n.t("מהקלטה", "From recording"))
                     + " · "
                     + L10n.isolate(String(format: "%.1f",
                                           lib.approxLengthKm))
                     + " " + L10n.kmShort)
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu {
                Button(L10n.t("בחר שביל זה", "Select this trail")) {
                    model.selectLibraryTrail(lib)
                }
                Button(L10n.t("שנה שם", "Rename")) {
                    renameText = lib.name
                    renameTarget = lib
                }
                Button(L10n.delete, role: .destructive) {
                    deleteTarget = lib
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(Palette.secondary)
                    .frame(width: 40, height: 40)
            }
        }
        .padding(8)
        .background(lib.id == model.activeTrailId
                    ? Palette.tint : .clear,
                    in: RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .onTapGesture { model.selectLibraryTrail(lib) }
    }
}

// MARK: - Elevation (inside route points sheet)

struct ElevationSection: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let samples = ElevationBuilder.samples(
            geometry: model.geometry, route: model.computedRoute)
        VStack(alignment: .leading, spacing: 6) {
            Divider().overlay(Palette.divider)
            Text(L10n.t("פרופיל גובה", "Elevation profile"))
                .font(.headline)
                .foregroundStyle(Palette.text)
            if model.computedRoute == nil {
                Text(L10n.t("הגדר התחלה וסיום כדי לראות פרופיל גובה.",
                            "Set start and finish to see the elevation profile."))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
            } else if samples.count < 2 {
                Text(L10n.t("אין נתוני גובה למסלול הזה.",
                            "No elevation data for this route."))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
            } else {
                let stats = ElevationBuilder.stats(samples)
                Text(L10n.t("עלייה", "Ascent") + " "
                     + L10n.formatDistance(stats.ascentM) + " · "
                     + L10n.t("ירידה", "Descent") + " "
                     + L10n.formatDistance(stats.descentM) + " · "
                     + L10n.isolate(String(format: "%.0f–%.0f",
                                           stats.minM, stats.maxM))
                     + " " + L10n.metresShort)
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                ElevationProfileView(
                    samples: samples,
                    totalM: model.computedRoute?.totalM
                        ?? samples.last?.distanceM ?? 0,
                    currentProgressM: model.monitoring
                        && model.snapshot.progressKnown
                        ? model.snapshot.doneM : nil,
                    startLabel: model.routePoints.first.map {
                        L10n.pointDisplayName(
                            $0, index: 0, count: model.routePoints.count)
                    } ?? L10n.start,
                    endLabel: model.routePoints.last.map {
                        L10n.pointDisplayName(
                            $0, index: model.routePoints.count - 1,
                            count: model.routePoints.count)
                    } ?? L10n.finish)
                    .frame(height: 150)
            }
        }
    }
}

// MARK: - Offline maps

struct OfflineSheet: View {
    @EnvironmentObject private var model: AppModel
    @State private var modes: Set<MapBaseMode> = [.regular, .topo]
    @State private var plan: TileStore.Plan?
    @State private var planError: String?
    @State private var areaName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Phase2Header(title: L10n.t("מפות לא מקוונות",
                                           "Offline maps"),
                             systemImage: "arrow.down.circle")
                Divider().overlay(Palette.divider)
                Text(L10n.t(
                    "הורדת אריחי מפה לאורך המסלול המוגדר (או כל השביל אם אין מסלול), כדי שהמפה תעבוד בלי רשת. אריחים שנצפו נשמרים גם אוטומטית במטמון.",
                    "Download map tiles along the defined route (or the whole trail when no route is set) so the map works without network. Viewed tiles are also cached automatically."))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
                ForEach(MapBaseMode.allCases, id: \.self) { mode in
                    Toggle(modeLabel(mode), isOn: Binding(
                        get: { modes.contains(mode) },
                        set: { on in
                            if on { modes.insert(mode) }
                            else { modes.remove(mode) }
                            plan = nil
                        }))
                }
                if let progress = model.downloadProgress {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: Double(progress.done),
                                     total: Double(max(1, progress.total)))
                        Text(L10n.t("מוריד…", "Downloading…") + " "
                             + L10n.isolate("\(progress.done)/\(progress.total)"))
                            .font(.subheadline)
                            .foregroundStyle(Palette.secondary)
                        phase2Button(L10n.cancel, filled: false) {
                            model.cancelOfflineDownload()
                        }
                    }
                } else if let plan {
                    Text(L10n.isolate("\(plan.tiles.count)") + " "
                         + L10n.t("אריחים", "tiles") + " · ~"
                         + formatBytes(plan.estimatedBytes)
                         + (plan.overCap
                            ? " · " + L10n.t("מעל המגבלה — קצר את המסלול",
                                             "over the limit — shorten the route")
                            : ""))
                        .font(.body.bold())
                        .foregroundStyle(plan.overCap
                                         ? Palette.red : Palette.text)
                    TextField(L10n.t("שם האזור", "Area name"),
                              text: $areaName)
                        .textFieldStyle(.roundedBorder)
                    phase2Button(L10n.t("הורד עכשיו", "Download now")) {
                        let name = areaName.trimmingCharacters(
                            in: .whitespaces)
                        model.startOfflineDownload(
                            name: name.isEmpty
                                ? model.activeTrailName : name,
                            plan: plan)
                        self.plan = nil
                    }
                    .disabled(plan.overCap)
                    .opacity(plan.overCap ? 0.5 : 1)
                } else {
                    if let planError {
                        Text(planError)
                            .font(.subheadline)
                            .foregroundStyle(Palette.red)
                    }
                    phase2Button(L10n.t("חשב הורדה למסלול",
                                        "Plan download for route")) {
                        do {
                            plan = try model.offlinePlan(modes: modes)
                            planError = nil
                            if areaName.isEmpty {
                                areaName = model.activeTrailName
                            }
                        } catch {
                            planError = L10n.t(
                                "לא הצלחתי לחשב הורדה למסלול הזה.",
                                "Could not plan a download for this route.")
                        }
                    }
                    .disabled(modes.isEmpty)
                }
                Divider().overlay(Palette.divider)
                Text(L10n.t("אזורים שהורדו", "Downloaded areas"))
                    .font(.headline)
                    .foregroundStyle(Palette.text)
                if model.offlineAreas.isEmpty {
                    Text(L10n.t("עדיין אין אזורים שהורדו.",
                                "No downloaded areas yet."))
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondary)
                }
                ForEach(model.offlineAreas) { area in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(area.name)
                                .font(.body.bold())
                                .foregroundStyle(Palette.text)
                                .lineLimit(1)
                            Text(formatDate(area.createdAt) + " · "
                                 + L10n.isolate("\(area.tileCount)") + " "
                                 + L10n.t("אריחים", "tiles") + " · "
                                 + formatBytes(area.sizeBytes))
                                .font(.caption)
                                .foregroundStyle(Palette.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Button(role: .destructive) {
                            model.deleteOfflineArea(id: area.id)
                        } label: {
                            Image(systemName: "trash")
                                .frame(width: 40, height: 40)
                        }
                        .accessibilityLabel(L10n.delete)
                    }
                }
                Divider().overlay(Palette.divider)
                HStack {
                    Text(L10n.t("מטמון אריחים שנצפו", "Viewed-tile cache")
                         + " · " + formatBytes(model.dynamicCacheBytes))
                        .font(.subheadline)
                        .foregroundStyle(Palette.text)
                    Spacer()
                    Button(L10n.t("נקה", "Clear")) {
                        model.clearDynamicTileCache()
                    }
                    .font(.body.bold())
                }
            }
            .padding(20)
        }
        .presentationDetents([.large])
        .onAppear { model.refreshOfflineState() }
    }

    private func modeLabel(_ mode: MapBaseMode) -> String {
        switch mode {
        case .regular: return L10n.regular
        case .topo: return L10n.topographic
        case .satellite: return L10n.aerialPhoto
        }
    }
}

// MARK: - Recordings

struct RecordingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @State private var shareItem: ShareItem?
    @State private var exportError: String?
    @State private var addTarget: RecordingMeta?
    @State private var addName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Phase2Header(title: L10n.t("הקלטות מסלול",
                                           "Track recordings"),
                             systemImage: "record.circle")
                    .sheet(item: $shareItem) { item in
                        ShareSheet(url: item.url)
                    }
                Divider().overlay(Palette.divider)
                Text(L10n.t(
                    "ההקלטה מתחילה אוטומטית עם הניטור (אפשר לכבות בהגדרות) ונשמרת נקודה־נקודה על האייפון.",
                    "Recording starts automatically with monitoring (can be turned off in Settings) and is saved point by point on the iPhone."))
                    .font(.subheadline)
                    .foregroundStyle(Palette.secondary)
                    .alert(L10n.t("GPX", "GPX"),
                           isPresented: Binding(
                               get: { exportError != nil },
                               set: { if !$0 { exportError = nil } })) {
                        Button(L10n.t("אישור", "OK"), role: .cancel) {
                            exportError = nil
                        }
                    } message: {
                        Text(exportError ?? "")
                    }
                if model.recordings.isEmpty {
                    Text(L10n.t("עדיין אין הקלטות.",
                                "No recordings yet."))
                        .font(.body)
                        .foregroundStyle(Palette.secondary)
                }
                ForEach(model.recordings) { meta in
                    recordingRow(meta)
                }
                if model.viewingRecordingId != nil {
                    phase2Button(L10n.t("הסתר מהמפה", "Hide from map"),
                                 filled: false) {
                        model.clearViewedRecording()
                    }
                }
            }
            .padding(20)
        }
        .presentationDetents([.large])
        .onAppear { model.refreshRecordings() }
        .alert(L10n.t("שם השביל מההקלטה", "Trail name from recording"),
               isPresented: Binding(
                   get: { addTarget != nil },
                   set: { if !$0 { addTarget = nil } })) {
            TextField(L10n.t("שם", "Name"), text: $addName)
            Button(L10n.t("הוסף כשביל", "Add as trail")) {
                if let target = addTarget {
                    model.addRecordingAsTrail(target, name: addName)
                }
                addTarget = nil
            }
            Button(L10n.cancel, role: .cancel) { addTarget = nil }
        }
    }

    private func recordingRow(_ meta: RecordingMeta) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(formatDate(meta.startedAt))
                        .font(.body.bold())
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(L10n.formatKm(meta.distanceM) + " · "
                         + formatDuration(meta.durationSec) + " · "
                         + L10n.isolate("\(meta.pointCount)") + " "
                         + L10n.t("נקודות", "points"))
                        .font(.caption)
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if model.viewingRecordingId == meta.id {
                    Text("✓").font(.body.bold())
                        .foregroundStyle(Palette.green)
                }
            }
            HStack(spacing: 8) {
                smallButton(L10n.t("הצג במפה", "Show on map")) {
                    model.viewRecording(meta)
                }
                smallButton(L10n.t("ייצוא GPX", "Export GPX")) {
                    if let url = model.makeRecordingExportFile(meta) {
                        shareItem = ShareItem(url: url)
                    } else {
                        exportError = L10n.t("ייצוא GPX נכשל",
                                             "GPX export failed")
                    }
                }
                smallButton(L10n.t("הוסף כשביל", "Add as trail")) {
                    addName = L10n.t("הקלטה", "Recording") + " "
                        + formatDate(meta.startedAt)
                    addTarget = meta
                }
                Button(role: .destructive) {
                    model.deleteRecording(meta)
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 40, height: 40)
                        .background(Palette.tint,
                                    in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityLabel(L10n.delete)
            }
        }
        .padding(10)
        .background(Palette.tint.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: 14))
    }

    private func smallButton(_ title: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.bold())
                .foregroundStyle(Palette.onTint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(Palette.tint,
                            in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

// MARK: - Places / key points lists + details

struct PlacesSheet: View {
    @EnvironmentObject private var model: AppModel
    @State private var detailPlace: TrailPlace?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Phase2Header(title: L10n.t("מקומות ושירותים",
                                           "Places and services"),
                             systemImage: "mappin.circle")
                Divider().overlay(Palette.divider)
                Toggle(L10n.t("הצג על המפה", "Show on map"),
                       isOn: Binding(
                           get: { model.settings.showPlaces },
                           set: { model.setShowPlaces($0) }))
                if !model.isBuiltinActive {
                    Button {
                        model.fetchImportedPlaces()
                    } label: {
                        HStack {
                            if model.fetchingPlaces {
                                ProgressView()
                            }
                            Text(model.fetchingPlaces
                                 ? L10n.t("טוען מקומות…",
                                          "Loading places…")
                                 : L10n.t("טען מקומות מהרשת (Overpass)",
                                          "Load places online (Overpass)"))
                                .font(.body.bold())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Palette.green,
                                    in: RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(model.fetchingPlaces)
                    Text(L10n.t(
                        "שולח את קו המסלול ל־Overpass (OpenStreetMap) ומחזיר מקומות עם שמות עד כק״מ מהמסלול. נשמר במכשיר.",
                        "Sends the route line to Overpass (OpenStreetMap) and returns named places within about 1 km. Stored on device."))
                        .font(.caption)
                        .foregroundStyle(Palette.secondary)
                    if let message = model.placesFetchMessage {
                        Text(message)
                            .font(.subheadline.bold())
                            .foregroundStyle(Palette.secondary)
                    }
                }
                if model.places.isEmpty {
                    Text(L10n.t("אין מקומות לשביל הזה.",
                                "No places for this trail."))
                        .font(.body)
                        .foregroundStyle(Palette.secondary)
                }
                ForEach(sortedPlaces) { place in
                    Button {
                        detailPlace = place
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: place.sfSymbolName)
                                .foregroundStyle(Palette.onTint)
                                .frame(width: 40, height: 40)
                                .background(Palette.tint, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(place.displayName(hebrew: L10n.isHebrew))
                                    .font(.body.bold())
                                    .foregroundStyle(Palette.text)
                                    .lineLimit(1)
                                Text(place.categoryLabel
                                     + (place.alongTrailM.map {
                                         " · " + L10n.fromStart + " "
                                             + L10n.formatKm($0)
                                       } ?? ""))
                                    .font(.caption)
                                    .foregroundStyle(Palette.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .presentationDetents([.large])
        .sheet(item: $detailPlace) { place in
            PlaceDetailSheet(place: place)
                .environment(\.layoutDirection,
                             L10n.isHebrew ? .rightToLeft : .leftToRight)
        }
    }

    private var sortedPlaces: [TrailPlace] {
        model.places.sorted {
            ($0.alongTrailM ?? .greatestFiniteMagnitude)
                < ($1.alongTrailM ?? .greatestFiniteMagnitude)
        }
    }
}

struct PlaceDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    let place: TrailPlace
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Phase2Header(title: place.displayName(hebrew: L10n.isHebrew),
                         systemImage: place.sfSymbolName)
            Text(place.categoryLabel)
                .font(.headline)
                .foregroundStyle(Palette.text)
            if let along = place.alongTrailM {
                Text(L10n.fromStart + " " + L10n.formatKm(along))
                    .foregroundStyle(Palette.secondary)
            }
            Text(L10n.t("מרחק מהשביל", "Distance from trail") + " "
                 + L10n.formatDistance(place.distToTrailM))
                .foregroundStyle(Palette.secondary)
            if model.hasFix, let fix = model.fixCoord {
                Text(L10n.t("מרחק ממך", "Distance from you") + " "
                     + L10n.formatDistance(
                        TrailMath.haversineM(fix, place.coord)))
                    .foregroundStyle(Palette.secondary)
            }
            ExternalLinksRow(
                coord: place.coord,
                name: place.displayName(hebrew: L10n.isHebrew))
            Spacer(minLength: 0)
        }
        .padding(20)
        .presentationDetents([.medium])
    }
}

struct KeyPointsSheet: View {
    @EnvironmentObject private var model: AppModel
    @State private var detailPoint: KeyPoint?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Phase2Header(title: L10n.t("נקודות מפתח", "Key points"),
                             systemImage: "star.circle")
                Divider().overlay(Palette.divider)
                Toggle(L10n.t("הצג על המפה", "Show on map"),
                       isOn: Binding(
                           get: { model.settings.showKeyPoints },
                           set: { model.setShowKeyPoints($0) }))
                if model.keyPoints.isEmpty {
                    Text(L10n.t("אין נקודות מפתח לשביל הזה.",
                                "No key points for this trail."))
                        .font(.body)
                        .foregroundStyle(Palette.secondary)
                }
                ForEach(Array(sortedPoints.enumerated()),
                        id: \.element.id) { index, point in
                    Button {
                        detailPoint = point
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: point.hasQuestion
                                  ? "star.fill" : "star")
                                .foregroundStyle(Palette.orange)
                                .frame(width: 40, height: 40)
                                .background(Palette.tint, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(point.displayTitle(index: index))
                                    .font(.body.bold())
                                    .foregroundStyle(Palette.text)
                                    .lineLimit(1)
                                Text((point.categoryHe ?? "")
                                     + (point.alongTrailM.map {
                                         " · " + L10n.fromStart + " "
                                             + L10n.formatKm($0)
                                       } ?? ""))
                                    .font(.caption)
                                    .foregroundStyle(Palette.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
        .presentationDetents([.large])
        .sheet(item: $detailPoint) { point in
            KeyPointDetailSheet(point: point)
                .environment(\.layoutDirection,
                             L10n.isHebrew ? .rightToLeft : .leftToRight)
        }
    }

    private var sortedPoints: [KeyPoint] {
        model.keyPoints.sorted {
            ($0.alongTrailM ?? .greatestFiniteMagnitude)
                < ($1.alongTrailM ?? .greatestFiniteMagnitude)
        }
    }
}

struct KeyPointDetailSheet: View {
    let point: KeyPoint
    @State private var answerRevealed = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Phase2Header(title: point.displayName,
                             systemImage: "star.fill")
                if let category = point.categoryHe, !category.isEmpty {
                    Text(category)
                        .font(.subheadline.bold())
                        .foregroundStyle(Palette.orange)
                }
                Text(point.explanationHe)
                    .font(.body)
                    .foregroundStyle(Palette.text)
                if let question = point.questionHe, !question.isEmpty {
                    Divider().overlay(Palette.divider)
                    Text(question)
                        .font(.body.bold())
                        .foregroundStyle(Palette.text)
                    if answerRevealed, let answer = point.answerHe {
                        Text(answer)
                            .font(.body)
                            .foregroundStyle(Palette.onTint)
                            .padding(12)
                            .background(Palette.tint,
                                        in: RoundedRectangle(cornerRadius: 14))
                    } else if point.answerHe != nil {
                        phase2Button(L10n.t("גלה תשובה", "Reveal answer")) {
                            answerRevealed = true
                        }
                    }
                }
                if let source = point.sourceURL,
                   let url = URL(string: source) {
                    Link(point.sourceDisplayName, destination: url)
                        .font(.subheadline)
                }
                ExternalLinksRow(coord: point.coord, name: point.nameHe)
                if !L10n.isHebrew {
                    Text(L10n.t("", "Key point texts are in Hebrew."))
                        .font(.caption)
                        .foregroundStyle(Palette.secondary)
                }
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
    }
}
