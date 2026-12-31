import Foundation

/// Interface language follows the system language, as Android L10n:
/// Hebrew when the first preferred language is Hebrew, English otherwise.
/// Strings reuse the Android L10n dictionary wording where it exists.
enum L10n {
    static let isHebrew: Bool = {
        guard let first = Locale.preferredLanguages.first else { return false }
        let lang = Locale(identifier: first).language.languageCode?.identifier ?? ""
        return lang == "he" || lang == "iw"
    }()

    static func t(_ hebrew: String, _ english: String) -> String {
        isHebrew ? hebrew : english
    }

    // App / general
    static var appName: String { t("על המפה", "On the Map") }
    static var menu: String { t("תפריט", "Menu") }
    static var close: String { t("סגור", "Close") }
    static var cancel: String { t("ביטול", "Cancel") }
    static var delete: String { t("מחק", "Delete") }
    static var settings: String { t("הגדרות", "Settings") }
    static var about: String { t("אודות", "About") }
    static var version: String { t("גרסה", "Version") }
    static var on: String { t("מופעל", "On") }
    static var off: String { t("כבוי", "Off") }
    static var none: String { t("אין", "None") }

    // Monitoring / status
    static var startMonitoring: String { t("התחל ניטור", "Start monitoring") }
    static var stopMonitoring: String { t("עצור ניטור", "Stop monitoring") }
    static var monitoringStarted: String {
        t("הניטור התחיל — אפשר לכבות מסך", "Monitoring started — you can turn the screen off")
    }
    static var monitoringOff: String { t("הניטור כבוי", "Monitoring is off") }
    static var onTrail: String { t("על השביל", "On trail") }
    static var offTrail: String { t("מחוץ לשביל", "Off trail") }
    static var driftingFromTrail: String { t("מתרחק מהשביל", "Drifting from trail") }
    static var youLeftTheTrail: String { t("סטית מהשביל", "You left the trail") }
    static var backOnTrail: String { t("חזרת לשביל", "Back on trail") }
    static var deviation: String { t("סטייה", "Deviation") }
    static var farFromRoute: String { t("רחוק מהמסלול", "Far from route") }
    static var searchingLocation: String {
        t("מחפש מיקום מדויק…", "Searching for accurate location…")
    }
    static var noLocationYet: String { t("אין מיקום עדיין", "No location yet") }
    static var lastAccuracy: String { t("דיוק אחרון", "Last accuracy") }
    static var reducedAccuracy: String { t("דיוק מופחת", "Reduced accuracy") }
    static var trailWord: String { t("השביל", "Trail") }
    static var iAmOnTheTrail: String { t("אני על השביל", "I am on the trail") }

    // Route / progress
    static var remaining: String { t("נשאר", "Remaining") }
    static var toFinish: String { t("לסיום", "To finish") }
    static var arrival: String { t("הגעה", "Arrival") }
    static var estimatedArrival: String { t("הגעה משוערת", "Estimated arrival") }
    static var total: String { t("סך הכול", "Total") }
    static var pace: String { t("קצב", "Pace") }
    static var routePoints: String { t("נקודות מסלול", "Route points") }
    static var start: String { t("התחלה", "Start") }
    static var finish: String { t("סיום", "Finish") }
    static var waypoint: String { t("נקודת ביניים", "Waypoint") }
    static var point: String { t("נקודה", "Point") }
    static var addPoint: String { t("הוסף נקודה", "Add point") }
    static var addStartAndFinish: String { t("הוסף התחלה וסיום", "Add start and finish") }
    static var finishMissing: String { t("חסר סיום", "Finish missing") }
    static var clearAllPoints: String { t("נקה את כל הנקודות", "Clear all points") }
    static var deletePoint: String { t("מחק נקודה", "Delete point") }
    static var resetPace: String { t("איפוס קצב", "Reset pace") }
    static var tapMapToChoosePoint: String {
        t("הקש על המפה לבחירת נקודה", "Tap the map to choose a point")
    }
    static var pointsDeleted: String { t("הנקודות נמחקו", "Points deleted") }
    static var nextPoint: String { t("הנקודה הבאה", "Next point") }
    static var fromStart: String { t("מההתחלה", "From start") }

    // Trails / layers
    static var trails: String { t("שבילים", "Trails") }
    static var trailLibrary: String { t("ספריית שבילים", "Trail library") }
    static var builtIn: String { t("מובנה", "Built in") }
    static var activeNow: String { t("פעיל עכשיו", "Active now") }
    static var tapToSelect: String { t("הקש לבחירה", "Tap to select") }
    static var selectThisTrail: String { t("בחר שביל זה", "Select this trail") }
    static var stopMonitoringToChangeTrail: String {
        t("עצור קודם את הניטור כדי להחליף שביל",
          "Stop monitoring first to change trail")
    }
    static var mapLayers: String { t("שכבות מפה", "Map layers") }
    static var regular: String { t("רגילה", "Regular") }
    static var topographic: String { t("טופוגרפית", "Topographic") }
    static var aerialPhoto: String { t("תצלום אוויר", "Aerial photo") }
    static var regularMapSubtitle: String { t("מפת OpenStreetMap", "OpenStreetMap map") }
    static var topoSubtitle: String {
        t("בישראל Israel Hiking Map, בחו״ל OpenTopoMap",
          "Israel Hiking Map in Israel, OpenTopoMap abroad")
    }
    static var aerialSubtitle: String {
        t("לוויין Esri — נטען מהרשת, בלי הורדה מראש",
          "Esri satellite — loads online, no download first")
    }
    static var centreOnMap: String { t("מרכז במפה", "Centre on map") }
    static var followMe: String { t("עקוב אחריי", "Follow me") }
    static var backToNorth: String { t("חזרה לצפון", "Back to north") }

    // Settings / alerts
    static var alertSettings: String { t("הגדרות התראה", "Alert settings") }
    static var deviationThreshold: String {
        t("סף התראת סטייה", "Deviation alert threshold")
    }
    static var alertAbove: String { t("התרע מעל", "Alert above") }
    static var defaultThreshold: String { t("סף ברירת מחדל", "Default threshold") }
    static var alertSound: String { t("צליל התראה", "Alert sound") }
    static var vibration: String { t("רטט", "Vibration") }
    static var repeatReminder: String { t("תזכורת חוזרת", "Repeat reminder") }
    static var whileOffTrail: String { t("כל עוד אתה מחוץ לשביל", "While you are off trail") }
    static var muteReminders: String { t("השתק תזכורות", "Mute reminders") }
    static var remindersMuted: String { t("תזכורות מושתקות", "Reminders muted") }
    static var reminder: String { t("תזכורת", "reminder") }
    static var topoTilesError: String {
        t("אריחי המפה הטופוגרפית לא נטענו — בדוק חיבור לאינטרנט",
          "Topographic tiles failed to load — check internet")
    }
    static var satelliteTilesError: String {
        t("תצלום האוויר לא נטען — בדוק חיבור לאינטרנט",
          "Aerial photo failed to load — check internet")
    }
    static var everyMinutes: String { t("כל", "Every") }
    static var minutesShort: String { t("דק׳", "min") }

    // Permissions
    static var permissions: String { t("הרשאות", "Permissions") }
    static var locationPermission: String { t("מיקום", "Location") }
    static var notificationsPermission: String { t("התראות", "Notifications") }
    static var permissionGranted: String { t("הרשאה מאושרת", "Permission granted") }
    static var permissionMissing: String {
        t("חסרה הרשאה — הקש לתיקון", "Permission missing — tap to fix")
    }
    static var alwaysLocation: String { t("תמיד", "Always") }
    static var whileUsingLocation: String { t("בזמן השימוש", "While using the app") }
    static var locationDenied: String { t("המיקום חסום", "Location is blocked") }
    static var openIOSSettings: String { t("פתח הגדרות iOS", "Open iOS Settings") }
    static var locationExplanation: String {
        t("כדי להתריע כשסטית מהשביל גם כשהמסך כבוי, האפליקציה צריכה מיקום מדויק ורשות מיקום ״תמיד״. המיקום המדויק נשאר על האייפון; חיפוש מקומות שולח רק שם ואזור כללי.",
          "To alert you when you leave the trail even with the screen off, the app needs precise location and \"Always\" location permission. Precise location stays on the iPhone; place search sends only a name and a coarse area.")
    }
    static var notificationExplanation: String {
        t("התראות משמשות רק להתראת סטייה מהשביל ולחזרה לשביל בזמן ניטור.",
          "Notifications are used only for off-trail and back-on-trail alerts while monitoring.")
    }
    static var continueWord: String { t("המשך", "Continue") }
    static var notNow: String { t("לא עכשיו", "Not now") }

    // About / Phase 1 limits
    static var phase1Note: String {
        t("גרסת iPhone שלב 2: מפה, שבילים, ניטור סטייה, נקודות מסלול, מפות לא־מקוונות, GPX, הקלטות, גובה, מקומות ונקודות מפתח, חיפוש מקומות וקישורי Google/Waze, כיול ״אני על השביל״, פניות והנחיה קולית, סוגי פעילות ואבחון. חיפוש נשלח ל־Nominatim עם אזור כללי; מקומות למסלול מיובא נטענים מ־Overpass רק בלחיצה.",
          "iPhone Phase 2: map, trails, deviation monitoring, route points, offline maps, GPX, recordings, elevation, places and key points, place search and Google/Waze links, \"I am on the trail\" calibration, turn and voice guidance, activity profiles and diagnostics. Search goes to Nominatim with a coarse area; imported-route places load from Overpass only on tap.")
    }
    static var attribution: String {
        t("נתוני מפה, שבילים ומקומות: © OpenStreetMap contributors · OpenFreeMap · Israel Hiking Map · OpenTopoMap · Esri. הסברי נקודות מפתח עשויים להתבסס על ויקיפדיה. מנוע מפה: MapLibre.",
          "Map, trail and place data: © OpenStreetMap contributors · OpenFreeMap · Israel Hiking Map · OpenTopoMap · Esri. Key-point explanations may be based on Wikipedia. Map engine: MapLibre.")
    }
    static var iosAlertLimit: String {
        t("ב־iOS צליל התראה מוגבל לכ־30 שניות ואינו עוקף מצב שקט/מיקוד כמו באנדרואיד.",
          "On iOS a notification sound is limited to about 30 seconds and cannot override Silent/Focus like on Android.")
    }

    // Units / formatting (Android: <1000 m rounded metres, else 1-decimal km)
    static var metresShort: String { t("מ׳", "m") }
    static var kmShort: String { t("ק״מ", "km") }
    static var kmhShort: String { t("קמ״ש", "km/h") }

    /// Wrap a number run in Unicode LTR isolates inside Hebrew text.
    static func isolate(_ s: String) -> String {
        isHebrew ? "\u{2066}\(s)\u{2069}" : s
    }

    static func formatDistance(_ metres: Double) -> String {
        if metres.isNaN || metres == .greatestFiniteMagnitude { return "—" }
        if metres < 1000 {
            return isolate(String(Int(metres.rounded()))) + " " + metresShort
        }
        return isolate(String(format: "%.1f", metres / 1000.0)) + " " + kmShort
    }

    static func formatKm(_ metres: Double) -> String {
        if metres.isNaN { return "—" }
        return isolate(String(format: "%.1f", metres / 1000.0)) + " " + kmShort
    }

    static func formatClock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return isolate(f.string(from: date))
    }

    static func compassName(bearing: Double) -> String {
        let he = ["צפון", "צפון־מזרח", "מזרח", "דרום־מזרח",
                  "דרום", "דרום־מערב", "מערב", "צפון־מערב"]
        let en = ["north", "northeast", "east", "southeast",
                  "south", "southwest", "west", "northwest"]
        let names = isHebrew ? he : en
        let normalized = ((bearing.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360)
        let i = Int((normalized / 45.0).rounded()) % 8
        return names[i]
    }

    /// "השביל 80 מטר צפון־מערב" / "Trail 80 m northwest"
    static func directionToTrailText(distanceM: Double, bearing: Double) -> String {
        if isHebrew {
            let dist: String
            if distanceM < 1000 {
                dist = isolate(String(Int(distanceM.rounded()))) + " מטר"
            } else {
                dist = formatDistance(distanceM)
            }
            return "השביל \(dist) \(compassName(bearing: bearing))"
        }
        return "Trail \(formatDistance(distanceM)) \(compassName(bearing: bearing))"
    }

    static func roleLabel(index: Int, count: Int) -> String {
        if count <= 1 || index == 0 { return start }
        if index == count - 1 { return finish }
        return waypoint
    }

    static func pointDisplayName(_ point: RoutePoint, index: Int, count: Int) -> String {
        let trimmed = point.name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        if count <= 1 || index == 0 { return start }
        if index == count - 1 { return finish }
        return "\(self.point) \(index)"
    }
}
