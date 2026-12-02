# Brain Rot - מדריך הגדרה

כלי שעוזר להתמודד עם גלילה אובססיבית בטלפון: אווטאר מוח שמתחיל כל בוקר ב-100% חיים ומתנוון ככל שאתה פותח אפליקציות "מזיקות למוח". הדשבורד הוא אתר (`brainrot.html`), והחיבור לטלפון עצמו נעשה דרך **אוטומציות אישיות (Personal Automations)** באפליקציית Shortcuts של אפל.

## חשוב להבין לפני שמתחילים

- **זה לא חסימה אמיתית.** אתר בדפדפן לא יכול לגשת ל-Screen Time API הפרטי של אפל ולא יכול למנוע מאפליקציה להיפתח. מה שהמנגנון הזה כן עושה: ברגע שאפליקציה מסומנת נפתחת, Shortcuts מציג עליך התרעה חוסמת (Alert) עם אחוז חיי המוח הנוכחי - חיכוך אמיתי, לא חסימה אמיתית.
- **אין שרת.** כל הנתונים נשמרים ב-GitHub Gist אחד שלך. כל החישוב (דעיכת האחוזים) קורה בתוך אוטומציית ה-Shortcuts עצמה, בלי קוד שרת ובלי חשבון נוסף מעבר ל-GitHub שכבר יש לך.
- **הטוקן (GitHub token) נשמר רק בטלפון שלך**, בתוך פעולות ה-Shortcuts. לעולם אל תכניס אותו לקוד של האתר.

## שלב 1: יצירת ה-Gist

1. היכנס ל-https://gist.github.com (מחובר עם המשתמש שלך).
2. צור Gist חדש **Secret** (לא Public) עם שני קבצים:

   **`state.json`:**
   ```json
   {
     "date": "2026-12-02",
     "health": 100,
     "events": [],
     "openSessions": {}
   }
   ```
   (שים כל תאריך - הוא יתעדכן אוטומטית ביום הראשון שבו תרוץ אוטומציה).

   **`config.json`:**
   ```json
   {
     "timezone": "Asia/Jerusalem",
     "flaggedApps": {
       "Instagram": { "openPenalty": 3, "perMinute": 2, "sessionCap": 20 }
     }
   }
   ```
   זה רק דוגמה - תוסיף/תשנה את האפליקציות והמספרים לפי מה שמתאים לך (ראה "כיוונון" בסוף המדריך).

3. לחץ "Create secret gist".
4. שמור את ה-**Gist ID** - המחרוזת הארוכה בכתובת ה-URL אחרי שם המשתמש שלך (`https://gist.github.com/USERNAME/<GIST_ID>`).

## שלב 2: יצירת Personal Access Token

1. היכנס ל-https://github.com/settings/tokens?type=beta (Fine-grained tokens).
2. "Generate new token".
3. תחת **Permissions**, הגבל ל-**Gists: Read and write** בלבד. בלי גישה לריפוזיטוריז בכלל.
4. צור את הטוקן והעתק אותו **פעם אחת** (לא תוכל לראות אותו שוב) - תדביק אותו בתוך פעולות ה-Shortcuts בשלב הבא.

## שלב 3: חיבור הדשבורד

1. פתח את `brainrot.html` בספארי בטלפון.
2. בטופס ההגדרה הראשוני, הזן את שם המשתמש שלך ב-GitHub ואת ה-Gist ID. את הטוקן אפשר להזין גם כן אם אתה רוצה כפתור "איפוס ידני" בדשבורד - זה אופציונלי ונשמר רק בדפדפן שלך (localStorage), לא נשלח לשום מקום חוץ מ-GitHub.
3. הוסף את הדף למסך הבית: **שתף ⬆️ → הוסף למסך הבית**. זה ייתן לך אייקון עצמאי שפותח את Brain Rot כמו אפליקציה.

## שלב 4: בניית האוטומציות ב-Shortcuts

צריך לבנות **שתי אוטומציות לכל אפליקציה מסומנת** (נפתחת + נסגרת) ועוד **אוטומציית תזכורת אחת**. בכל האוטומציות: טרigger App, הפעל "Run Immediately" (לא "Ask Before Running").

### א. "\<App\> נפתח" (לכל אפליקציה מסומנת)

**Automation → New → App → בחר את האפליקציה → Is Opened → Run Immediately**

רצף הפעולות:
1. **Get Contents of URL** — `GET` ל-`https://api.github.com/gists/<GIST_ID>`
   - Headers: `Authorization: token <הטוקן שלך>`, `Accept: application/vnd.github+json`
2. **Get Dictionary Value** — "files" → "state.json" → "content", ואז שוב **Get Dictionary Value** מתוך הטקסט שהתקבל (צריך "Get Dictionary from Input" קודם) כדי לקבל `date`, `health`, `events`, `openSessions`.
3. **If** — האם `date` שונה מהתאריך המקומי של היום (`Current Date` בפורמט `yyyy-MM-dd`)?
   - **Then**: הגדר `health = 100`, `events = []`, `openSessions = {}` (משתני Shortcuts).
   - **Otherwise**: השתמש בערכים שהתקבלו מה-Gist כפי שהם.
4. **Calculate** — `health - openPenalty` (הערך של `openPenalty` לאפליקציה הזו, לפי מה שהגדרת ב-`config.json` - אפשר גם לקודד אותו ישירות באוטומציה אם קל יותר, כל עוד הוא תואם למה שרשום ב-config).
5. **If** — התוצאה קטנה מ-0 → השתמש ב-0.
6. עדכן את `openSessions["<App>"]` לחותמת הזמן הנוכחית (`Current Date` בפורמט ISO8601).
7. **Get Contents of URL** — `PATCH` ל-`https://api.github.com/gists/<GIST_ID>`, אותם Headers, Body:
   ```json
   {"files":{"state.json":{"content":"<ה-JSON המעודכן, כמחרוזת>"}}}
   ```
8. **Show Alert** — כותרת "🧠 Brain Rot", הודעה: `בריאות המוח: <health>% — עדיין בטוח שאתה רוצה להיכנס?`

### ב. "\<App\> נסגר" (לכל אפליקציה מסומנת)

**Automation → New → App → בחר את האפליקציה → Is Closed → Run Immediately**

רצף דומה ל-(א), אבל:
- בשלב 4: אם יש `openSessions["<App>"]`, חשב `duration = (עכשיו - openSessions["<App>"]) בדקות` (**Date Difference**), ואז `decay = min(duration * perMinute, sessionCap)`, הורד מה-health, ומחק את `openSessions["<App>"]`.
- בלי Alert בסוף - שקט לגמרי.

### ג. "Brain Rot תזכורת" (אוטומציה אחת, לא תלוית אפליקציה)

**Automation → New → Time of Day → בחר שעות (למשל כל שעתיים, 9:00–21:00) → Run Immediately**

1. **Get Contents of URL** — `GET` ל-`https://api.github.com/gists/<GIST_ID>` (אותם Headers).
2. חלץ את `health` מתוך `state.json`.
3. **Show Notification** (לא Alert - כדי שתעבוד גם כשהטלפון נעול) — "🧠 Brain Rot: בריאות המוח כרגע \<health\>%".

## הערות חשובות שלא ניתן לאמת מרחוק

- אוטומציות App Open/Close עשויות לדרוש אישור ידני חד-פעמי בפעם הראשונה. ודא ש-"Ask Before Running" כבוי ב-**Settings → Shortcuts**, אחרת כל פתיחה תעצור ותבקש אישור.
- עדכוני iOS יכולים לאפס את ההגדרה הזו מחדש - כדאי לבדוק מדי פעם.
- אוטומציות לפי שעה עלולות להתעכב ב-Low Power Mode או קליטה חלשה.
- הטוקן מאוחסן בתוך פעולות ה-Shortcuts, שמסתנכרנות דרך iCloud כברירת מחדל של האפליקציה - שווה לדעת את זה.

## כיוונון (אחריך)

ערוך את `config.json` ישירות ב-Gist (באתר github.com) כדי להוסיף/להסיר אפליקציות מסומנות ולשנות את מספרי הדעיכה (`openPenalty`, `perMinute`, `sessionCap`). אין צורך לפרוס מחדש שום דבר - הדשבורד וה-Shortcuts קוראים את ה-Gist בזמן אמת.

## שדרוג עתידי אפשרי

אם בניית כל אוטומציה ידנית עם כל השלבים האלה מרגישה מסורבלת מדי, יש אופציה לשדרג בעתיד: פונקציית שרת קטנה (למשל ב-Vercel, עם התחברות דרך GitHub - בלי צורך בחשבון/סיסמה חדשים) שתעשה את כל חישוב הדעיכה בצד שרת, ותקצר כל אוטומציה לקריאת HTTP אחת בלבד. זה לא נדרש להתחלה.
