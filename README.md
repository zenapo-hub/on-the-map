# On the Map / על המפה — iPhone, Phase 2 (v0.3.0)

Native iOS version of the Android app (phone v2.17), built in phases.
Phase 1 (v0.1.0) compiled on Zvika's Mac, the map loaded and an off-trail
alert arrived. Phase 2a (v0.2.0/v0.2.1) added offline maps, the GPX
library, recordings, elevation, places and key points, and fixed GPX
import from inside the library sheet plus dark-mode text.
**Phase 2b (v0.3.0) adds:** place search, Google/Waze links, "I am on
the trail" calibration, turn + voice guidance, activity profiles
(walking/running/cycling), diagnostics/readiness, and places for
imported routes via Overpass.

It is *ready to install and test* — written on Linux without Xcode, so
the first compile happens on your Mac. If Xcode shows an error, send a
screenshot or the exact error text and it will be fixed.

---

## English

### What is included

- MapLibre map (same page/style as Android): regular (OpenFreeMap),
  topographic (Israel Hiking Map in Israel, OpenTopoMap abroad) and
  aerial photo (Esri) layers; Hebrew/English following the iPhone
  language; OSM attribution on the map.
- 9 embedded trails (Israel Trail, Golan, Jerusalem, Kinneret, Northern
  Galilee, Megiddo, Valley of Springs, Besor, Makhtesh Ramon) plus a
  library of imported GPX trails and recorded tracks, each with its own
  route points, colour, activity and threshold.
- Monitoring (never auto-starts): deviation, threshold alert, repeat
  reminder, mute, back-on-trail confirmation, back-to-trail arrow,
  background alerts with the screen off (needs "Always" + precise
  location), track recording while monitoring.
- Route points with done/remaining/percent/pace/ETA and an elevation
  profile. Turn banner + vibration at significant bends (right = one
  pulse, left = two) and optional voice guidance (Hebrew or English,
  chosen in Settings; spoken only if a voice for that language is
  installed on the iPhone).
- Activity per trail: walking (50 m default threshold), running (75 m),
  cycling (100 m), with matching expected pace for ETA. A threshold you
  pick by hand is kept and wins over the activity default.
- "I am on the trail" calibration (Settings): stand on the blazed trail
  and tap; a local map-line offset up to 75 m is corrected, fading with
  distance (gone by 1.5 km) and time (gone after 3 hours). Cancel any
  time in Settings.
- Offline maps: viewed-tile cache (150 MB) and downloadable route
  corridors, so a downloaded route works in Airplane Mode.
- Places and key points along built-in trails, with explanations and
  quiz questions. For an imported route, the Places sheet can load
  named places within about 1 km from Overpass (OpenStreetMap) — only
  when you tap the button; results are stored on the iPhone.
- Place search (menu): by name (Hebrew works), by coordinates, or by
  pasting a Waze/Google Maps link (share text around it is fine). Tap a
  result to pin it on the map, or + to add it as a route point. Place
  and key-point details have Google Maps / Waze / Street View buttons.
- Diagnostics & readiness (menu): permissions, precise location, GPS
  accuracy and fix age, calibration, voice, battery, a voice test, and
  a shareable diagnostic log. Nothing in it leaves the iPhone unless
  you share the log yourself.

### Network, permissions, data

- Permissions: **location and notifications only**. No account, no API
  keys, no analytics, no external packages, no scripts.
- Map tiles/labels: `tiles.openfreemap.org`, `israelhiking.osm.org.il`,
  `tile.opentopomap.org`, `server.arcgisonline.com`.
- Place search: the query text plus a coarse ~1-degree area around your
  position (bias only) go to `nominatim.openstreetmap.org`. Your precise
  location is never sent. Searches are debounced and cached; local
  trail places are also matched offline on the device.
- Imported-route places (only on tap): the route line goes to Overpass
  (`overpass-api.de`, `lz4.overpass-api.de`, `overpass.kumi.systems`)
  and named places near it come back.
- Pasted short links are sent to Google/Waze to resolve them; long
  links and Waze geohash links are decoded on the device. The Google
  Maps / Waze / Street View buttons open those sites/apps with the
  point's coordinates when you tap them.
- Stored on the iPhone: settings, per-trail points/threshold/activity/
  calibration, imported trails, recordings, offline map areas, fetched
  places, and a capped diagnostic log (~64 KB). Delete trails,
  recordings and offline areas inside the app; deleting the app removes
  everything.

### Honest iOS limits

- A notification sound is limited to about 30 seconds and cannot
  override Silent mode / Focus like an Android alarm loop.
- Background alerts need **Always** + precise location; with only
  "While using the app" they work only while the app is on screen.
- Voice guidance needs a Hebrew/English voice installed in iOS
  (Settings → Accessibility → Spoken Content); without one the app says
  so and stays silent rather than speaking in a wrong accent.
- Not yet: Apple Watch companion, share extension.

### Install / update (Mac + Xcode)

Updates go through this GitHub repository. Close Xcode completely
before applying a patch that touches the project file, then in the
repository folder apply the patch, commit and push, reopen Xcode,
reselect your Personal Team and press Run. Never commit the Personal
Team selection (the repository is public) and never send your Apple ID
password or codes to anyone — sign in only inside Xcode. A free Apple
ID signing expires after **7 days**; press Run again to refresh — do
not delete the app, so trails, recordings and settings survive.

### Device test for v0.3.0

1. About shows 0.3.0 (4).
2. Menu → Search place: search a Hebrew place name, tap it (purple pin),
   then search again and tap + to add it as a route point. Paste a Waze
   or Google Maps link and check it resolves.
3. Settings → switch activity to Running: default threshold becomes
   75 m (unless you picked one by hand); back to Walking = 50 m.
4. Outdoors on a trail: Settings → "I am on the trail", check deviation
   drops near zero; clear the calibration afterwards.
5. With a route defined, walk a real bend: turn banner from 120 m,
   vibration at 35 m; enable voice guidance and hear the turn.
6. Menu → Diagnostics & readiness: screenshot it; run the voice test.
7. Imported trail → Places → "Load places online (Overpass)".

### Licensing note

Trail/place data is substantially OpenStreetMap-derived (© OpenStreetMap
contributors, ODbL); key-point texts may derive from Wikipedia; aerial
imagery may need a separate commercial licence. Check attribution and
licensing before any commercial or App Store publication. MapLibre and
the RTL-text plugin keep their bundled licences.

---

## עברית

### מה כלול

- מפת MapLibre (אותו דף וסגנון כמו באנדרואיד): שכבות רגילה
  (OpenFreeMap), טופוגרפית (Israel Hiking Map בישראל, OpenTopoMap
  בחו״ל) ותצלום אוויר (Esri); עברית/אנגלית לפי שפת האייפון; ייחוס
  OSM על המפה.
- 9 שבילים מובנים (שביל ישראל, הגולן, ירושלים, סובב כנרת, גליל
  עליון, מגידו, עמק המעיינות, הבשור, סובב מכתש רמון) וספריית שבילי
  GPX מיובאים והקלטות, לכל אחד נקודות מסלול, צבע, פעילות וסף משלו.
- ניטור (לא מתחיל לבד): סטייה, התראת סף, תזכורת חוזרת, השתקה,
  אישור חזרה לשביל, חץ חזרה לשביל, התראות ברקע עם מסך כבוי (צריך
  מיקום ״תמיד״ ומדויק), הקלטת מסלול בזמן ניטור.
- נקודות מסלול עם נעשה/נשאר/אחוז/קצב/הגעה ופרופיל גבהים. באנר פנייה
  ורטט בעיקולים משמעותיים (ימינה = פעימה אחת, שמאלה = שתיים) והנחיה
  קולית אופציונלית (עברית או אנגלית, בהגדרות; מדברת רק אם מותקן קול
  לשפה באייפון).
- סוג פעילות לכל שביל: הליכה (סף ברירת מחדל 50 מ׳), ריצה (75 מ׳),
  אופניים (100 מ׳), עם קצב צפוי מתאים להגעה. סף שנבחר ידנית נשמר
  וגובר על ברירת המחדל.
- כיול ״אני על השביל״ (הגדרות): עמוד על השביל המסומן והקש; היסט
  מקומי של קו המפה עד 75 מטר מתוקן, דועך עם מרחק (נעלם ב־1.5 ק״מ)
  וזמן (נעלם אחרי 3 שעות). אפשר לבטל בכל רגע בהגדרות.
- מפות לא מקוונות: מטמון אריחים שנצפו (150MB) והורדת מסדרון מסלול,
  כך שמסלול שהורד עובד במצב טיסה.
- מקומות ונקודות מפתח לאורך שבילים מובנים, עם הסברים ושאלות. למסלול
  מיובא, חלון המקומות יכול לטעון מקומות עם שמות עד כק״מ מ־Overpass
  (OpenStreetMap) — רק בלחיצה; התוצאות נשמרות באייפון.
- חיפוש מקום (תפריט): לפי שם (גם בעברית), לפי נ״צ, או בהדבקת קישור
  Waze/Google Maps (גם עם טקסט שיתוף מסביב). הקש על תוצאה לסיכה על
  המפה, או + להוספה כנקודת מסלול. בפרטי מקום ונקודת מפתח יש כפתורי
  Google Maps / Waze / Street View.
- אבחון ומוכנות (תפריט): הרשאות, מיקום מדויק, דיוק GPS וגיל מיקום,
  כיול, קול, סוללה, בדיקת קול ויומן אבחון לשיתוף. שום דבר לא יוצא
  מהאייפון אלא אם שיתפת את היומן בעצמך.

### רשת, הרשאות, נתונים

- הרשאות: **מיקום והתראות בלבד**. בלי חשבון, בלי מפתחות API, בלי
  אנליטיקה, בלי חבילות חיצוניות, בלי סקריפטים.
- אריחי מפה ותוויות: `tiles.openfreemap.org`,
  `israelhiking.osm.org.il`, `tile.opentopomap.org`,
  `server.arcgisonline.com`.
- חיפוש מקומות: טקסט החיפוש ואזור כללי של כמעלה סביב מיקומך (הטיה
  בלבד) נשלחים ל־`nominatim.openstreetmap.org`. המיקום המדויק לא
  נשלח לעולם. החיפוש מושהה ומטומן; מקומות השביל גם מותאמים לא
  מקוון במכשיר.
- מקומות למסלול מיובא (רק בלחיצה): קו המסלול נשלח ל־Overpass
  (`overpass-api.de`, `lz4.overpass-api.de`, `overpass.kumi.systems`)
  ומקומות עם שמות לידו חוזרים.
- קישורים קצרים מודבקים נשלחים ל־Google/Waze לפענוח; קישורים ארוכים
  וקישורי Waze עם geohash מפוענחים במכשיר. כפתורי Google Maps /
  Waze / Street View פותחים את האתרים/אפליקציות עם נ״צ הנקודה
  בלחיצה.
- נשמר באייפון: הגדרות, נקודות/סף/פעילות/כיול לכל שביל, שבילים
  מיובאים, הקלטות, אזורי מפה לא מקוונת, מקומות שנטענו ויומן אבחון
  מוגבל (כ־64KB). מחיקת שבילים, הקלטות ואזורים בתוך האפליקציה;
  מחיקת האפליקציה מוחקת הכול.

### מגבלות iOS בכנות

- צליל התראה מוגבל לכ־30 שניות ואינו עוקף מצב שקט/מיקוד כמו לולאת
  אזעקה באנדרואיד.
- התראות ברקע צריכות מיקום **״תמיד״** ומדויק; עם ״בזמן השימוש״
  בלבד הן עובדות רק כשהאפליקציה על המסך.
- הנחיה קולית צריכה קול עברית/אנגלית מותקן ב־iOS (הגדרות ← נגישות
  ← תוכן מדובר); בלי קול האפליקציה אומרת זאת ושותקת במקום לדבר
  במבטא שגוי.
- עדיין לא: אפליקציית Apple Watch, הרחבת שיתוף.

### התקנה / עדכון (Mac + Xcode)

עדכונים עוברים דרך מאגר GitHub הזה. סגור את Xcode לגמרי לפני החלת
פאץ׳ שנוגע בקובץ הפרויקט, ואז בתיקיית המאגר החל את הפאץ׳, עשה
commit ו־push, פתח שוב את Xcode, בחר שוב Personal Team ולחץ Run.
אל תעשה commit לבחירת ה־Personal Team (המאגר ציבורי) ואל תשלח לאיש
את סיסמת Apple ID או קודים — התחבר רק בתוך Xcode. חתימת Apple ID
חינמית פגה אחרי **7 ימים**; לחץ Run שוב לרענון — אל תמחק את
האפליקציה, כדי ששבילים, הקלטות והגדרות יישמרו.

### בדיקת מכשיר ל־v0.3.0

1. אודות מראה 0.3.0 (4).
2. תפריט ← חיפוש מקום: חפש שם מקום בעברית, הקש עליו (סיכה סגולה),
   ואז חפש שוב והקש + להוספה כנקודת מסלול. הדבק קישור Waze או
   Google Maps ובדוק שהוא מפוענח.
3. הגדרות ← החלף פעילות לריצה: סף ברירת המחדל 75 מ׳ (אלא אם בחרת
   ידנית); חזרה להליכה = 50 מ׳.
4. בחוץ על שביל: הגדרות ← ״אני על השביל״, בדוק שהסטייה יורדת
   לכמעט אפס; בטל את הכיול אחר כך.
5. עם מסלול מוגדר, לך בעיקול אמיתי: באנר פנייה מ־120 מ׳, רטט
   ב־35 מ׳; הפעל הנחיה קולית ושמע את הפנייה.
6. תפריט ← אבחון ומוכנות: צלם מסך; הרץ בדיקת קול.
7. שביל מיובא ← מקומות ← ״טען מקומות מהרשת (Overpass)״.

### רישוי

נתוני שבילים ומקומות מבוססים במידה רבה על OpenStreetMap
(© OpenStreetMap contributors, ODbL); הסברי נקודות מפתח עשויים
להתבסס על ויקיפדיה; תצלום אוויר עשוי לדרוש רישיון מסחרי נפרד.
בדוק ייחוס ורישוי לפני פרסום מסחרי או ב־App Store. ל־MapLibre
ולתוסף RTL-text נשמרים הרישיונות המצורפים.
