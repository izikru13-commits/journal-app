import Photos
import SwiftUI

/// "12,000 photos. No order at all." over a wall of the user's own thumbnails.
struct OrganizeIntroView: View {
    @EnvironmentObject private var organize: OrganizeStore
    let onStart: (Bool) -> Void
    let onClose: () -> Void

    @State private var mosaic: [PHAsset] = []
    @State private var total = 0
    @State private var useClaude = false
    @State private var hasKey = false
    @State private var confirmCost = false
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 46

    /// Above this estimate the user confirms before Claude starts (billed to their Anthropic account).
    private let confirmAboveDollars = 1.0

    var body: some View {
        ZStack {
            Theme.organizeBackground
            mosaicWall
            LinearGradient(colors: [Theme.navyDeep.opacity(0.35), Theme.navyDeep.opacity(0.82), Theme.navyDeep.opacity(0.96)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .padding(12)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("סגור")
                    .accessibilityIdentifier("organize.introClose")
                }
                Spacer()

                Text("הגלריה שלי")
                    .font(.headline)
                    .foregroundStyle(Theme.subtle)
                VStack(spacing: 0) {
                    Text("\(Format.number(total)) תמונות.")
                        .font(.system(size: heroSize, weight: .heavy, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    Text("בלי שום סדר.")
                        .font(.system(size: heroSize, weight: .heavy, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(Theme.aurora)
                }
                Text("ממיין את כל הגלריה לאלבומים – טיולים, אנשים, מסמכים, צילומי מסך ועוד – ומוצא כפילויות ותמונות מטושטשות שאפשר למחוק.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.subtle)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)

                modeSection
                Spacer()

                Button {
                    if useClaude && hasKey && claudeCost >= confirmAboveDollars {
                        confirmCost = true
                    } else {
                        onStart(useClaude && hasKey)
                    }
                } label: {
                    Label("התחל סידור חכם", systemImage: "sparkles")
                }
                .buttonStyle(GlowButtonStyle())
                .accessibilityIdentifier("organize.start")
                .confirmationDialog("הערכת עלות: \(ClaudeClassifier.formatCost(claudeCost))", isPresented: $confirmCost,
                                    titleVisibility: .visible) {
                    Button("להתחיל עם Claude") { onStart(true) }
                    Button("למיין על המכשיר, בחינם") { onStart(false) }
                    Button("ביטול", role: .cancel) {}
                } message: {
                    Text("העלות תחויב בחשבון Anthropic שלך. כדאי להגדיר תקרת הוצאה חודשית ב-Anthropic Console.")
                }

                Text("שום דבר לא נמחק או זז בלי אישור שלך")
                    .font(.caption)
                    .foregroundStyle(Theme.subtle)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .foregroundStyle(.white)
        .onAppear(perform: load)
    }

    @ViewBuilder
    private var modeSection: some View {
        if hasKey {
            VStack(spacing: 10) {
                Picker("אופן המיון", selection: $useClaude) {
                    Text("על המכשיר · חינם").tag(false)
                    Text("עם Claude").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: useClaude) { value in organize.update { $0.useClaude = value } }

                if useClaude {
                    Text(claudeEstimate)
                        .font(.caption)
                        .foregroundStyle(Theme.subtle)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.top, 6)
        } else {
            Label("רוצים מיון חכם עוד יותר? אפשר לחבר את Claude בהגדרות.", systemImage: "wand.and.stars")
                .font(.caption)
                .foregroundStyle(Theme.subtle)
                .padding(.top, 6)
        }
    }

    /// Photos that would be sent to Claude (the rest already have a cached answer).
    private var claudePhotos: Int {
        let cached = organize.data.analyses.values.filter { $0.claude != nil }.count
        return max(0, total - cached)
    }

    private var claudeCost: Double {
        ClaudeClassifier.estimatedCost(photos: claudePhotos, model: organize.data.claudeModel)
    }

    private var claudeEstimate: String {
        let model = organize.data.claudeModel
        let cost = ClaudeClassifier.formatCost(claudeCost)
        return "\(model.title) · הערכת עלות: \(cost) ל-\(Format.number(claudePhotos)) תמונות.\nתמונות מוקטנות נשלחות ל-Anthropic לצורך המיון."
    }

    private var mosaicWall: some View {
        GeometryReader { geo in
            let columns = 6
            let side = geo.size.width / CGFloat(columns)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 0), count: columns), spacing: 0) {
                ForEach(Array(mosaic.enumerated()), id: \.offset) { _, asset in
                    AssetImage(asset: asset, pixelSize: CGSize(width: 160, height: 160))
                        .frame(width: side, height: side)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .clipped()
        }
        .ignoresSafeArea()
        .opacity(0.6)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func load() {
        hasKey = KeychainStore.apiKey != nil
        useClaude = hasKey && organize.data.useClaude
        let result = PhotoLibraryService.fetch(category: .all, newestFirst: true)
        total = result.count
        guard result.count > 0 else { return }
        // Fill the wall even for a small library by repeating photos.
        mosaic = (0..<96).map { result.object(at: $0 % result.count) }
    }
}
