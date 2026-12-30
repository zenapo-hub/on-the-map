# On the Map / על המפה — iPhone, Phase 1 (v0.1.0)

First native iOS version of the Android app (phone v2.17), built in phases.
This is **Phase 1 core**: map, the 9 embedded trails, GPS deviation
monitoring with alerts, and route points with progress/ETA.
It is *ready to install and test* — it was written on Linux without Xcode,
so the first compile happens on your Mac. If Xcode shows an error, send a
screenshot or the exact error text and it will be fixed.

---

## English

### What Phase 1 includes

- MapLibre map (same page and style as Android) with regular
  (OpenFreeMap), topographic (Israel Hiking Map in Israel, OpenTopoMap
  abroad) and aerial photo (Esri) layers, Hebrew/English labels following
  the iPhone language, OSM attribution on the map.
- 9 embedded trails: Israel Trail, Golan, Jerusalem, Kinneret, Northern
  Galilee, Megiddo, Valley of Springs, Besor, Makhtesh Ramon. Trail data
  is inside the app and works offline. **Map tiles need internet in
  Phase 1** (offline tile downloads are Phase 2).
- Start/stop monitoring (never auto-starts). Deviation from the trail,
  threshold alert (default 50 m, adjustable per trail: 25/50/75/100/150),
  approaching/deviated status, back-to-trail compass arrow, alert
  notification + sound + vibration, repeat reminder (default every
  2 minutes, adjustable), mute, back-on-trail confirmation.
- Route points: tap the map to add start / waypoints / finish (snapped to
  the trail), sorted in walking direction, with done/remaining, percent,
  pace and ETA. Points and threshold are saved per trail.
- Background monitoring with the screen off (needs "Always" location).

### Not yet (Phase 2)

Offline map downloads, GPX import/export, track recording, places,
key points, place search, elevation profile, calibration, turn/voice
guidance, Apple Watch.

### Honest iOS limits

- A notification sound is limited to about 30 seconds and cannot override
  Silent mode / Focus like an Android alarm loop. Keep the phone unmuted
  if the alert sound matters.
- Background alerts need location permission **Always** + precise
  location. With only "While using the app", alerts work only while the
  app is open on screen.
- iOS shows a blue location indicator while monitoring in the background.

### Install on your iPhone (Mac + Xcode)

1. Unzip `on-the-map-ios-v0.1.0.zip` on your Mac.
2. Open `OnTheMap/OnTheMap.xcodeproj` in Xcode.
3. Select the **OnTheMap** target → **Signing & Capabilities** → choose
   your **Personal Team** (your Apple ID). Never send your Apple ID
   password or codes to anyone; sign in only inside Xcode.
4. Connect the iPhone by cable, unlock it, tap **Trust** if asked.
5. At the top of Xcode, choose your **physical iPhone by name** as the run
   destination (not a simulator).
6. Press **Run** (▶). If macOS asks for your Mac login password for
   codesign/keychain, enter it and choose **Always Allow**.
7. If the iPhone says Developer Mode is required: Settings → Privacy &
   Security → Developer Mode → On, restart if asked, then Run again.
8. If launch is blocked because the developer certificate is not trusted:
   Settings → General → VPN & Device Management → trust your developer
   app, then open **On the Map** again.
9. If Xcode says the bundle identifier `com.zvika.onthemap` is taken,
   change it slightly in Signing & Capabilities (for example
   `com.zvika.onthemap2`) and Run again.

Free Apple ID signing expires after **7 days**. To refresh, connect the
iPhone and press Run again — do not delete the app, so saved route points
and settings survive.

### First device test

1. Open the app (no permission prompt yet). The map and Israel Trail
   should appear; if tiles are blank, check internet.
2. Tap the trail name, switch to a small trail (for example Besor) and
   back. Try the layers button: Regular / Topographic / Aerial photo.
3. Tap the bottom card → **Add point** → tap the map twice to set start
   and finish. The card should show total distance; pins should appear.
4. Go outdoors. Press **Start monitoring**. Read the explanation, tap
   Continue, allow precise location, choose **Always** when iOS asks,
   and allow notifications.
5. Walk on/near the trail: deviation should stay small. Walk more than
   the threshold away (default 50 m): after confirmation you should get
   the off-trail alert, arrow and direction text.
6. Lock the screen, stay off trail for the repeat interval (default
   2 minutes): a repeat notification should arrive.
7. Walk back to the trail: "Back on trail" confirmation. Press
   **Stop monitoring**.

Send back: any Xcode error screenshot, what the map/card showed, and
whether the locked-screen alert + repeat arrived.

### Data and safety

- Stored on the iPhone only: selected trail, route points and threshold
  per trail, settings (layer, sound/vibration/repeat), pace session.
  Deleting the app deletes this data.
- Your location is used on the device only and is never sent anywhere.
  There is no account, no analytics, no server of ours.
- Network: only the map page fetches tiles/labels over https from
  `tiles.openfreemap.org`, `israelhiking.osm.org.il`,
  `tile.opentopomap.org` and `server.arcgisonline.com` (Esri). No other
  network code; search the Swift sources for `URLSession` — there is none.
- Permissions: location (while monitoring) and notifications (alerts).
  Nothing else.
- The zip contains readable Swift source, the bundled MapLibre JS/CSS
  (licenses in `OnTheMap/Resources/Map/`), trail text data and an app
  icon. No executables, no scripts, no build phases that run commands,
  no package downloads at first Xcode open. You can scan it with an
  antivirus and read every file. No one can promise 100%, but there is
  nothing hidden to run on your Mac besides Xcode compiling Swift.
- Trail/map data is OpenStreetMap-derived (keep attribution). Check
  licensing before any commercial/App Store publication, including
  aerial imagery terms.

---

## עברית

### מה יש בשלב 1

- מפת MapLibre (אותו עמוד וסגנון כמו באנדרואיד) עם שכבות רגילה
  (OpenFreeMap), טופוגרפית (Israel Hiking Map בישראל, OpenTopoMap בחו״ל)
  ותצלום אוויר (Esri), שמות בעברית/אנגלית לפי שפת האייפון.
- 9 שבילים מובנים: שביל ישראל, הגולן, ירושלים, סובב כנרת, גליל עליון,
  מגידו, עמק המעיינות, הבשור, סובב מכתש רמון. נתוני השבילים בתוך
  האפליקציה ועובדים בלי רשת. **אריחי המפה צריכים אינטרנט בשלב 1**
  (הורדת מפות לא־מקוונות תגיע בשלב 2).
- התחלה/עצירה של ניטור (אף פעם לא מתחיל לבד). סטייה מהשביל, התראה מעל
  סף (ברירת מחדל 50 מטר, ניתן לשינוי לכל שביל), חץ חזרה לשביל, התראה
  עם צליל ורטט, תזכורת חוזרת (ברירת מחדל כל 2 דקות), השתקה, אישור
  חזרה לשביל.
- נקודות מסלול: הקשה על המפה מוסיפה התחלה / נקודות ביניים / סיום,
  עם עברת/נשאר, אחוז, קצב והגעה משוערת. הנקודות והסף נשמרים לכל שביל.
- ניטור ברקע עם מסך כבוי (צריך מיקום ״תמיד״).

### עוד לא (שלב 2)

הורדת מפות לא־מקוונות, ייבוא/ייצוא GPX, הקלטת מסלול, מקומות, נקודות
מפתח, חיפוש מקומות, פרופיל גובה, כיול, חיווי פניות/קולי, Apple Watch.

### מגבלות iOS בכנות

- צליל התראה מוגבל לכ־30 שניות ואינו עוקף מצב שקט/מיקוד כמו באנדרואיד.
  אם צליל ההתראה חשוב, השאר את הטלפון לא מושתק.
- התראות ברקע צריכות מיקום **״תמיד״** + מיקום מדויק. עם ״בזמן השימוש״
  בלבד ההתראות עובדות רק כשהאפליקציה פתוחה על המסך.
- iOS מציגה חיווי מיקום כחול בזמן ניטור ברקע.

### התקנה על האייפון (מק + Xcode)

1. פתח את `on-the-map-ios-v0.1.0.zip` במק.
2. פתח ב־Xcode את `OnTheMap/OnTheMap.xcodeproj`.
3. בחר את יעד **OnTheMap** ← **Signing & Capabilities** ← בחר את
   **ה־Personal Team** שלך (ה־Apple ID שלך). לעולם אל תשלח סיסמה או
   קודים לאף אחד; התחבר רק בתוך Xcode.
4. חבר את האייפון בכבל, פתח אותו, והקש **Trust** אם נשאלת.
5. בחלק העליון של Xcode בחר את **האייפון הפיזי שלך בשמו** כיעד הרצה
   (לא סימולטור).
6. לחץ **Run** (▶). אם המק מבקש סיסמת כניסה ל־codesign/keychain,
   הזן אותה ובחר **Always Allow**.
7. אם האייפון דורש Developer Mode: הגדרות ← פרטיות ואבטחה ←
   Developer Mode ← הפעל, הפעל מחדש אם נדרש, ואז Run שוב.
8. אם ההפעלה חסומה כי תעודת המפתח לא מהימנה: הגדרות ← כללי ←
   VPN וניהול מכשירים ← אשר את אפליקציית המפתח, ואז פתח שוב את
   **על המפה**.
9. אם Xcode אומר שהמזהה `com.zvika.onthemap` תפוס, שנה אותו מעט
   ב־Signing & Capabilities (למשל `com.zvika.onthemap2`) והרץ שוב.

חתימת Apple ID חינמית פגה אחרי **7 ימים**. כדי לחדש, חבר את האייפון
ולחץ Run שוב — אל תמחק את האפליקציה, כדי שהנקודות וההגדרות יישמרו.

### בדיקה ראשונה במכשיר

1. פתח את האפליקציה (עוד בלי בקשת הרשאה). המפה ושביל ישראל אמורים
   להופיע; אם האריחים ריקים, בדוק אינטרנט.
2. הקש על שם השביל, עבור לשביל קטן (למשל הבשור) ובחזרה. נסה את כפתור
   השכבות: רגילה / טופוגרפית / תצלום אוויר.
3. הקש על הכרטיס התחתון ← **הוסף נקודה** ← הקש פעמיים על המפה
   להתחלה וסיום. הכרטיס אמור להראות מרחק כולל והסיכות אמורות להופיע.
4. צא החוצה. לחץ **התחל ניטור**. קרא את ההסבר, לחץ המשך, אשר מיקום
   מדויק, בחר **״תמיד״** כש־iOS שואלת, ואשר התראות.
5. לך על השביל/לידו: הסטייה אמורה להישאר קטנה. התרחק מעבר לסף
   (ברירת מחדל 50 מטר): אחרי אישור אמורה להגיע התראת סטייה עם חץ
   וכיוון חזרה.
6. נעל את המסך, הישאר מחוץ לשביל למשך מרווח התזכורת (ברירת מחדל
   2 דקות): אמורה להגיע תזכורת חוזרת.
7. חזור לשביל: אישור ״חזרת לשביל״. לחץ **עצור ניטור**.

שלח בחזרה: צילום של כל שגיאת Xcode, מה המפה/הכרטיס הראו, והאם
ההתראה והתזכורת הגיעו עם מסך נעול.

### נתונים ובטיחות

- נשמר על האייפון בלבד: שביל נבחר, נקודות מסלול וסף לכל שביל, הגדרות
  (שכבה, צליל/רטט/תזכורת), מושב קצב. מחיקת האפליקציה מוחקת את הנתונים.
- המיקום שלך משמש רק במכשיר ולא נשלח לשום מקום. אין חשבון, אין
  אנליטיקה, אין שרת שלנו.
- רשת: רק עמוד המפה טוען אריחים/שמות ב־https מ־
  `tiles.openfreemap.org`, `israelhiking.osm.org.il`,
  `tile.opentopomap.org` ו־`server.arcgisonline.com` (Esri). אין קוד
  רשת אחר; חפש בקוד ה־Swift את `URLSession` — אין כזה.
- הרשאות: מיקום (בזמן ניטור) והתראות (התראות סטייה). שום דבר אחר.
- ה־zip מכיל קוד Swift קריא, MapLibre JS/CSS מובנה (רישיונות בתוך
  `OnTheMap/Resources/Map/`), נתוני שבילים בטקסט ואייקון. אין קבצי
  הרצה, אין סקריפטים, אין שלבי בנייה שמריצים פקודות, ואין הורדת
  חבילות בפתיחה ראשונה של Xcode. אפשר לסרוק באנטי־וירוס ולקרוא כל
  קובץ. אי אפשר להבטיח 100%, אבל אין שום דבר נסתר שירוץ במק מלבד
  Xcode שמקמפל Swift.
- נתוני המפה והשבילים מבוססי OpenStreetMap (שמור ייחוס). בדוק רישיונות
  לפני כל פרסום מסחרי/App Store, כולל תנאי תצלום האוויר.
