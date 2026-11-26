import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: ProgressStore
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var organize: OrganizeStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false
    @State private var keyInput = ""
    @State private var hasKey = KeychainStore.apiKey != nil

    private let goals = [20, 30, 50, 100, 200]

    var body: some View {
        NavigationStack {
            Form {
                Section("יעד יומי") {
                    Picker("פריטים ביום", selection: binding(\.dailyGoal)) {
                        ForEach(goals, id: \.self) { g in
                            Text("\(g) (כ-\(max(1, g * 6 / 60)) דק׳)").tag(g)
                        }
                    }
                }

                Section {
                    Toggle("תזכורת יומית", isOn: binding(\.reminderEnabled))
                    if store.data.reminderEnabled {
                        DatePicker("שעה", selection: reminderTime, displayedComponents: .hourAndMinute)
                    }
                } header: {
                    Text("תזכורת")
                } footer: {
                    Text("בשעה שנוחה לך: ״הגיע הזמן לנקות!״")
                }

                Section("סדר") {
                    Picker("להתחיל מ־", selection: binding(\.newestFirst)) {
                        Text("הישנות ביותר").tag(false)
                        Text("החדשות ביותר").tag(true)
                    }
                    .pickerStyle(.segmented)
                }

                claudeSection

                Section {
                    Button("איפוס ההתקדמות", role: .destructive) { confirmReset = true }
                } footer: {
                    Text("מוחק את רשימת הפריטים שכבר נסקרו, הרצף, הסטטיסטיקות ותוצאות הסידור החכם. לא מוחק שום תמונה ולא את האלבומים שכבר נוצרו.")
                }

                Section("פרטיות ונגישות") {
                    NavigationLink("מדיניות פרטיות") { PrivacyPolicyView() }
                        .accessibilityIdentifier("settings.privacy")
                    NavigationLink("הצהרת נגישות") { AccessibilityStatementView() }
                }

                Section("איך זה עובד") {
                    Label("ימינה – לשמור", systemImage: "arrow.right")
                    Label("שמאלה – למחיקה", systemImage: "arrow.left")
                    Label("למעלה – למועדפים", systemImage: "arrow.up")
                    Label("המחיקה קורית רק בסוף, אחרי אישור שלך", systemImage: "checkmark.shield")
                    Label("פריטים שנמחקו נשארים 30 יום ב״נמחקו לאחרונה״", systemImage: "trash")
                }
            }
            .navigationTitle("הגדרות")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("סגור") { dismiss() }
                }
            }
            .confirmationDialog("לאפס את כל ההתקדמות ואת תוצאות הסידור החכם?", isPresented: $confirmReset,
                                titleVisibility: .visible) {
                Button("איפוס", role: .destructive) {
                    store.resetProgress()
                    organize.resetCache()
                    reschedule()
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var claudeSection: some View {
        Section {
            if hasKey {
                Label("מפתח API שמור", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(Theme.keep)
                Picker("מודל", selection: modelBinding) {
                    ForEach(ClaudeModel.allCases) { model in
                        Text(model.title).tag(model)
                    }
                }
                Button("מחק את המפתח", role: .destructive) {
                    KeychainStore.apiKey = nil
                    hasKey = false
                    organize.update { $0.useClaude = false }
                }
            } else {
                SecureField("מפתח API של Anthropic (sk-ant-…)", text: $keyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("settings.claudeKey")
                Button("שמור מפתח") {
                    KeychainStore.apiKey = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    keyInput = ""
                    hasKey = KeychainStore.apiKey != nil
                    if hasKey { organize.update { $0.useClaude = true } }
                }
                .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).count < 20)
            }
        } header: {
            Text("סידור חכם עם Claude")
        } footer: {
            Text("אופציונלי. בלי מפתח, הסידור החכם רץ כולו על הטלפון. עם מפתח, תמונות מוקטנות (384 פיקסלים) נשלחות ל-Anthropic כדי למיין לקטגוריות כמו עבודה, המלצות מלקוחות וקבלות. העלות לפי השימוש בחשבון שלך – Opus 5.5 בערך 2$ לכל 1,000 תמונות, Haiku 5.5 בערך 5 סנט. המפתח נשמר ב-Keychain של הטלפון.")
        }
    }

    private var modelBinding: Binding<ClaudeModel> {
        Binding(
            get: { organize.data.claudeModel },
            set: { value in organize.update { $0.claudeModel = value } }
        )
    }

    private func binding<T>(_ keyPath: WritableKeyPath<ProgressData, T>) -> Binding<T> {
        Binding(
            get: { store.data[keyPath: keyPath] },
            set: { value in
                store.update { $0[keyPath: keyPath] = value }
                reschedule()
            }
        )
    }

    private var reminderTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: store.data.reminderHour, minute: store.data.reminderMinute,
                                      second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                store.update {
                    $0.reminderHour = c.hour ?? 20
                    $0.reminderMinute = c.minute ?? 0
                }
                reschedule()
            }
        )
    }

    private func reschedule() {
        if store.data.reminderEnabled {
            Task { _ = await NotificationManager.requestPermission() }
        }
        NotificationManager.reschedule(enabled: store.data.reminderEnabled,
                                       hour: store.data.reminderHour,
                                       minute: store.data.reminderMinute,
                                       goal: store.data.dailyGoal,
                                       remaining: library.remaining[.all] ?? store.data.dailyGoal,
                                       todayDone: store.todayDone)
    }
}
