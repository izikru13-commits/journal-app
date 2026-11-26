import SwiftUI

enum LegalInfo {
    static let updated = "נובמבר 2026"
    static let contactURL = URL(string: "https://github.com/izikru13-commits/journal-app/issues")!
    static let anthropicTermsURL = URL(string: "https://www.anthropic.com/legal/commercial-terms")!
    static let applePrivacyURL = URL(string: "https://www.apple.com/legal/privacy/")!
}

/// The privacy policy, shown in the app (the same text is in gallery-cleaner/PRIVACY.md for the App Store link).
struct PrivacyPolicyView: View {
    var body: some View {
        LegalPage(title: "מדיניות פרטיות", sections: [
            ("בקצרה",
             "האפליקציה עובדת על הטלפון שלך. אין חשבון, אין שרת שלנו, אין פרסומות ואין אנליטיקס. אנחנו לא מקבלים שום מידע עליך או על התמונות שלך."),
            ("מה האפליקציה קוראת",
             "תמונות וסרטונים מהגלריה, רק אחרי שאישרת גישה, כולל התאריך והמיקום שנשמרו בהם. הם משמשים כדי להציג לך אותם, לסדר אותם לאלבומים ולמחוק את מה שבחרת."),
            ("מה נשמר בטלפון",
             "התקדמות הניקוי (אילו פריטים כבר עברת), ההגדרות, ותוצאות הסידור החכם (קטגוריות, קבוצות של כפילויות ושמות מקומות), כדי שסריקה חוזרת תהיה מהירה. תוצאות הסידור לא נכללות בגיבוי. הכל נמחק באיפוס בהגדרות או במחיקת האפליקציה."),
            ("מה יוצא מהטלפון: שמות של טיולים",
             "כדי לתת לטיול שם כמו \"טיול · אתונה\", נקודת המיקום המשוערת של הטיול (נקודה אחת לכל טיול, לא התמונות) נשלחת לשירות המפות של Apple. השימוש כפוף למדיניות הפרטיות של Apple."),
            ("מה יוצא מהטלפון: מיון עם Claude",
             "רק אם הוספת מפתח API ובחרת \"עם Claude\": תמונות מוקטנות (384 פיקסלים, בלי מיקום ובלי מטא-דאטה) נשלחות ל-Anthropic דרך המפתח שלך, כדי לבחור לכל תמונה אלבום. לפי התנאים המסחריים של Anthropic, הם לא מאמנים מודלים על תוכן שנשלח דרך ה-API. השימוש כפוף לתנאים של Anthropic בחשבון שלך. המפתח נשמר רק ב-Keychain של הטלפון הזה."),
            ("מחיקת תמונות",
             "שום דבר לא נמחק בלי אישור שלך ואישור של iOS. מה שנמחק עובר ל\"נמחקו לאחרונה\" באפליקציית תמונות, ואפשר לשחזר אותו עד 30 יום."),
            ("השליטה שלך",
             "כל המידע נמצא אצלך. אפשר למחוק אותו באיפוס בהגדרות או במחיקת האפליקציה, למחוק את מפתח Claude בהגדרות, ולבטל את הגישה לגלריה בהגדרות של iOS."),
            ("ילדים",
             "האפליקציה לא אוספת מידע על אף אחד, כולל ילדים.")
        ]) {
            Link("התנאים המסחריים של Anthropic", destination: LegalInfo.anthropicTermsURL)
            Link("מדיניות הפרטיות של Apple", destination: LegalInfo.applePrivacyURL)
            Link("יצירת קשר", destination: LegalInfo.contactURL)
        }
    }
}

struct AccessibilityStatementView: View {
    var body: some View {
        LegalPage(title: "הצהרת נגישות", sections: [
            ("מה עשינו",
             "לכל כפתור יש תיאור קולי ל-VoiceOver, לכל פעולת החלקה יש כפתור מקביל, הטקסט גדל עם הגדרת גודל הטקסט של הטלפון, והאנימציות נעצרות כשההגדרה \"הפחת תנועה\" פעילה. שום דבר לא נמחק בלי שלב אישור."),
            ("ידוע לנו",
             "התצוגה של הסריקה החיה (הכדור והתמונות שעפות לאלבומים) היא קישוט בלבד. כל המידע שבה מוצג גם כטקסט: מונים, שמות האלבומים ומספר התמונות בכל אחד."),
            ("נתקלת בבעיה?",
             "נשמח לשמוע ולתקן. אפשר לפנות אלינו בקישור למטה ולתאר מה לא עבד.")
        ]) {
            Link("יצירת קשר", destination: LegalInfo.contactURL)
        }
    }
}

private struct LegalPage<Links: View>: View {
    let title: String
    let sections: [(String, String)]
    let links: () -> Links

    init(title: String, sections: [(String, String)], @ViewBuilder links: @escaping () -> Links) {
        self.title = title
        self.sections = sections
        self.links = links
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("עודכן: \(LegalInfo.updated)")
                    .font(.footnote)
                    .foregroundStyle(Theme.subtle)
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(section.0)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(section.1)
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    links()
                }
                .font(.body.weight(.semibold))
                .tint(Theme.glow)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white)
        .background(Theme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
