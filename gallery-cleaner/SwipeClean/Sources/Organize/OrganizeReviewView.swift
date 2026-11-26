import Photos
import SwiftUI

/// "Your gallery is organized": the albums found, what can be deleted, and the buttons that apply it.
struct OrganizeReviewView: View {
    @ObservedObject var engine: OrganizeEngine
    @EnvironmentObject private var library: PhotoLibraryService
    @EnvironmentObject private var progress: ProgressStore
    let onDeleted: (Int64) -> Void
    let onClose: () -> Void

    @State private var opened: AlbumRef?
    @State private var appeared = false
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 34

    private struct AlbumRef: Identifiable { let id: String }

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    private var deletionAlbums: [ReviewAlbum] { engine.review.filter { $0.kind.isDeletion && !$0.ids.isEmpty } }
    private var regularAlbums: [ReviewAlbum] { engine.review.filter { !$0.kind.isDeletion } }

    var body: some View {
        ZStack {
            Theme.organizeBackground

            ScrollView {
                VStack(spacing: 18) {
                    header

                    if !deletionAlbums.isEmpty {
                        section("מומלץ למחוק", icon: "trash.fill", color: Theme.delete) {
                            LazyVGrid(columns: columns, spacing: 10) {
                                ForEach(deletionAlbums) { album in card(album) }
                            }
                        }
                    }

                    if !regularAlbums.isEmpty {
                        section("אלבומים", icon: "rectangle.stack.fill", color: Theme.glow) {
                            LazyVGrid(columns: columns, spacing: 10) {
                                ForEach(regularAlbums) { album in card(album) }
                            }
                        }
                    } else {
                        Text("לא נמצאו מספיק תמונות דומות כדי ליצור אלבומים.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.subtle)
                    }

                    if engine.unsortedCount > 0 {
                        Text("\(Format.number(engine.unsortedCount)) תמונות לא נכנסו לאף אלבום ונשארות כמו שהן.")
                            .font(.caption)
                            .foregroundStyle(Theme.subtle)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 230)
            }

            VStack {
                Spacer()
                actionBar
            }
        }
        .foregroundStyle(.white)
        .sheet(item: $opened) { ref in
            AlbumDetailView(engine: engine, albumID: ref.id)
                .environment(\.layoutDirection, .rightToLeft)
        }
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.6)) { appeared = true }
            Haptics.success()
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Theme.aurora)
                    .accessibilityHidden(true)
                    .frame(width: 96, height: 96)
                    .shadow(color: Theme.glow.opacity(0.8), radius: 24)
                Image(systemName: "checkmark")
                    .font(.system(size: 42, weight: .heavy))
                    .foregroundStyle(Theme.navyDeep)
            }
            .scaleEffect(appeared ? 1 : 0.4)
            .opacity(appeared ? 1 : 0)
            .padding(.top, 30)

            Text("הגלריה מסודרת")
                .font(.system(size: titleSize, weight: .heavy))
                .accessibilityIdentifier("organize.doneTitle")
            Text(summary)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.subtle)
                .multilineTextAlignment(.center)
            if engine.stats.scanned < engine.stats.total {
                Text("נסרקו \(Format.number(engine.stats.scanned)) מתוך \(Format.number(engine.stats.total)). בפעם הבאה הסריקה תמשיך מאותה נקודה.")
                    .font(.caption)
                    .foregroundStyle(Theme.flame)
                    .multilineTextAlignment(.center)
            }
            if let notice = engine.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(Theme.flame)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var summary: String {
        let albums = regularAlbums.filter(\.included).count
        var parts = ["\(Format.number(engine.stats.scanned)) תמונות", "\(albums) אלבומים"]
        if engine.deletionBytes > 0 { parts.append("\(Format.bytes(engine.deletionBytes)) מתפנים") }
        return parts.joined(separator: " · ")
    }

    private func section<Content: View>(_ title: String, icon: String, color: Color,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.headline.weight(.heavy))
                .foregroundStyle(color)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func card(_ album: ReviewAlbum) -> some View {
        Button {
            Haptics.impact(.light)
            opened = AlbumRef(id: album.id)
        } label: {
            AlbumCard(title: album.title, kind: album.kind, count: album.keptIDs.count,
                      assets: album.keptIDs.prefix(3).compactMap { engine.assets[$0] },
                      dimmed: !album.included)
        }
        .buttonStyle(.plain)
        .accessibilityHint("פותח את האלבום")
        .accessibilityIdentifier("organize.album")
    }

    private var actionBar: some View {
        VStack(spacing: 10) {
            if let message = engine.message {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.delete)
                    .multilineTextAlignment(.center)
            }

            if !engine.albumsToCreate.isEmpty || engine.albumsCreated {
                Button {
                    Task { await engine.createAlbums(library: library) }
                } label: {
                    if engine.albumsCreated {
                        Label("האלבומים נוצרו בתיקייה ״\(OrganizeEngine.folderTitle)״", systemImage: "checkmark.circle.fill")
                    } else {
                        Label("צור \(engine.albumsToCreate.count) אלבומים באפליקציית תמונות", systemImage: "rectangle.stack.badge.plus")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(color: engine.albumsCreated ? Theme.keep : Theme.indigo))
                .disabled(engine.working || engine.albumsCreated)
                .accessibilityIdentifier("organize.createAlbums")
            }

            if !engine.deletionIDs.isEmpty {
                Button {
                    Task {
                        if let bytes = await engine.deleteSuggested(library: library, progress: progress) {
                            onDeleted(bytes)
                        }
                    }
                } label: {
                    Label("מחק \(Format.number(engine.deletionIDs.count)) פריטים · \(Format.bytes(engine.deletionBytes))",
                          systemImage: "trash.fill")
                }
                .buttonStyle(PrimaryButtonStyle(color: Theme.delete))
                .disabled(engine.working)
                .accessibilityIdentifier("organize.delete")
            }

            Button("סיום", action: onClose)
                .font(.headline)
                .foregroundStyle(Theme.subtle)
                .accessibilityIdentifier("organize.close")

            if !engine.deletionIDs.isEmpty {
                Text("לפני המחיקה יופיע אישור של iOS. מה שנמחק נשאר 30 יום ב״נמחקו לאחרונה״.")
                    .font(.caption2)
                    .foregroundStyle(Theme.subtle)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .background(
            LinearGradient(colors: [Theme.navyDeep.opacity(0), Theme.navyDeep.opacity(0.95), Theme.navyDeep],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
    }
}

/// All photos of one album. Tap a photo to take it out (or, in a deletion album, to keep it).
struct AlbumDetailView: View {
    @ObservedObject var engine: OrganizeEngine
    let albumID: String
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 6)]

    private var album: ReviewAlbum? { engine.review.first { $0.id == albumID } }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let album {
                    content(album)
                }
            }
            .background(Theme.organizeBackground)
            .navigationTitle(album?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("סגור") { dismiss() }
                        .accessibilityIdentifier("album.close")
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func content(_ album: ReviewAlbum) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if album.kind.isDeletion {
                Label(album.title, systemImage: album.kind.icon)
                    .font(.title2.weight(.heavy))
                    .foregroundStyle(album.kind.color)
                Toggle("למחוק את התמונות באלבום הזה", isOn: includedBinding)
                    .tint(Theme.delete)
                    .accessibilityIdentifier("album.include")
            } else {
                TextField("שם האלבום", text: titleBinding)
                    .font(.title2.weight(.heavy))
                    .padding(12)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityIdentifier("album.title")
                Toggle("ליצור את האלבום הזה", isOn: includedBinding)
                    .tint(Theme.glow)
            }
            if let subtitle = album.subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.subtle)
            }
            Text(album.kind.isDeletion
                 ? "\(Format.number(album.keptIDs.count)) למחיקה · \(Format.bytes(engine.bytes(of: album.keptIDs))). הקש על תמונה כדי להשאיר אותה."
                 : "\(Format.number(album.keptIDs.count)) תמונות. הקש על תמונה כדי להוציא אותה מהאלבום.")
                .font(.footnote)
                .foregroundStyle(Theme.subtle)

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(album.ids, id: \.self) { id in
                    thumb(id, removed: album.removed.contains(id), deletion: album.kind.isDeletion)
                }
            }
        }
        .padding(16)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func thumb(_ id: String, removed: Bool, deletion: Bool) -> some View {
        if let asset = engine.assets[id] {
            Button {
                Haptics.impact(.light)
                toggle(id)
            } label: {
                AssetImage(asset: asset, pixelSize: CGSize(width: 300, height: 300))
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .opacity(removed ? 0.35 : 1)
                    .overlay(alignment: .topLeading) {
                        Image(systemName: badge(removed: removed, deletion: deletion))
                            .font(.title3)
                            .foregroundStyle(.white, badgeColor(removed: removed, deletion: deletion))
                            .padding(5)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(thumbLabel(asset: asset, removed: removed, deletion: deletion))
            .accessibilityIdentifier("album.thumb")
        }
    }

    private func thumbLabel(asset: PHAsset, removed: Bool, deletion: Bool) -> String {
        let what = asset.mediaType == .video ? "סרטון" : "תמונה"
        let date = Format.date(asset.creationDate)
        let state: String
        if deletion {
            state = removed ? "נשארת. הקש כדי לסמן למחיקה" : "מסומנת למחיקה. הקש כדי להשאיר"
        } else {
            state = removed ? "הוצאה מהאלבום. הקש כדי להחזיר" : "באלבום. הקש כדי להוציא"
        }
        return date.isEmpty ? "\(what), \(state)" : "\(what) מ-\(date), \(state)"
    }

    private func badge(removed: Bool, deletion: Bool) -> String {
        if deletion { return removed ? "checkmark.circle.fill" : "xmark.circle.fill" }
        return removed ? "minus.circle.fill" : "checkmark.circle.fill"
    }

    private func badgeColor(removed: Bool, deletion: Bool) -> Color {
        if deletion { return removed ? Theme.keep : Theme.delete }
        return removed ? Color.gray : Theme.glow
    }

    private func toggle(_ id: String) {
        guard let i = engine.review.firstIndex(where: { $0.id == albumID }) else { return }
        if engine.review[i].removed.contains(id) {
            engine.review[i].removed.remove(id)
        } else {
            engine.review[i].removed.insert(id)
        }
    }

    private var titleBinding: Binding<String> {
        Binding(
            get: { album?.title ?? "" },
            set: { value in
                guard let i = engine.review.firstIndex(where: { $0.id == albumID }) else { return }
                engine.review[i].title = value
                engine.review[i].renamed = true
            }
        )
    }

    private var includedBinding: Binding<Bool> {
        Binding(
            get: { album?.included ?? true },
            set: { value in
                guard let i = engine.review.firstIndex(where: { $0.id == albumID }) else { return }
                engine.review[i].included = value
            }
        )
    }
}
