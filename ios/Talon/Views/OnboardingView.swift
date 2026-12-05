import SwiftUI

/// The pages shown on the very first launch, before signing in: swipe left through a few of
/// the app's features. "Skip" or the last page's button goes on to the sign-in screen.
struct OnboardingView: View {
    let done: () -> Void
    @State private var page = 0
    private let count = 5

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button("Skip", action: done)
                        .font(.body.weight(.medium))
                        .opacity(page == 0 || page == count - 1 ? 0 : 1)
                        .disabled(page == 0 || page == count - 1)
                }
                .padding(.horizontal, 22)
                .frame(height: 44)

                TabView(selection: $page) {
                    WelcomePage().tag(0)
                    FeaturePage(title: "Your files, anywhere",
                                text: "Browse every folder, open pictures, stream videos, share, move and rename.") { FilesArt() }
                        .tag(1)
                    FeaturePage(title: "Photos, backed up",
                                text: "New photos and videos go to your NAS by themselves, Live Photos and edits included.") { BackupArt() }
                        .tag(2)
                    FeaturePage(title: "Home or away",
                                text: "Talon picks the right way to reach your NAS by itself, at home or on the go.") { AddressArt() }
                        .tag(3)
                    FeaturePage(title: "Yours alone",
                                text: "No cloud, no account with us. Everything stays on your own NAS, encrypted on the way.") { LockArt() }
                        .tag(4)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                HStack(spacing: 8) {
                    ForEach(0..<count, id: \.self) { i in
                        Capsule()
                            .fill(i == page ? activeDot : inactiveDot)
                            .frame(width: i == page ? 22 : 8, height: 8)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: page)
                .padding(.bottom, 28)
                .accessibilityElement()
                .accessibilityLabel("Page \(page + 1) of \(count)")

                Button {
                    if page < count - 1 {
                        withAnimation { page += 1 }
                    } else {
                        done()
                    }
                } label: {
                    Text(page == count - 1 ? "Connect to your NAS" : "Continue")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .foregroundStyle(page == 0 ? Onboarding.deep : .white)
                        .background(page == 0 ? Color.white : Color.accentColor,
                                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }
        }
        .tint(page == 0 ? Color.white : Color.accentColor)
        .animation(.easeInOut(duration: 0.25), value: page == 0)
    }

    @ViewBuilder private var background: some View {
        if page == 0 {
            LinearGradient(colors: [Onboarding.night, Onboarding.deep], startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            Color(uiColor: .systemBackground)
        }
    }

    private var activeDot: Color { page == 0 ? .white : .accentColor }
    private var inactiveDot: Color { page == 0 ? .white.opacity(0.3) : Color(uiColor: .systemGray4) }
}

/// whether the pages were shown already (UserDefaults)
enum Onboarding {
    static let key = "onboarding.seen"
    static let night = Color(red: 0.118, green: 0.106, blue: 0.294)    // #1e1b4b, as in the logo
    static let deep = Color(red: 0.180, green: 0.063, blue: 0.396)     // #2e1065
    static let soft = Color(red: 0.780, green: 0.788, blue: 1.0)       // #c7c9ff
}

private struct WelcomePage: View {
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Color(red: 0.506, green: 0.549, blue: 0.973).opacity(0.45), .clear],
                                         center: .center, startRadius: 0, endRadius: 210))
                    .frame(width: 420, height: 420)
                Image("Logo").resizable().frame(width: 170, height: 170)
                    .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 30, y: 20)
                    .accessibilityHidden(true)
            }
            .frame(height: 380)
            Spacer()
            Text("Talon").font(.system(size: 40, weight: .bold)).foregroundStyle(.white)
                .padding(.bottom, 12)
            Text("Your files and photos, on your own NAS.\nAlways with you.")
                .font(.body).foregroundStyle(Onboarding.soft).multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
    }
}

private struct FeaturePage<Art: View>: View {
    let title: String
    let text: String
    @ViewBuilder let art: () -> Art

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.1)).frame(width: 300, height: 300)
                art()
            }
            .frame(height: 380)
            .accessibilityHidden(true)
            Spacer()
            Text(title).font(.system(size: 30, weight: .bold)).multilineTextAlignment(.center)
                .padding(.bottom, 12)
            Text(text).font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 32)
            Spacer()
        }
    }
}

// MARK: the pictures on the pages

private struct Card<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        content()
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: Color.accentColor.opacity(0.18), radius: 20, y: 10)
    }
}

private func gradient(_ a: Color, _ b: Color) -> LinearGradient {
    LinearGradient(colors: [a, b], startPoint: .topLeading, endPoint: .bottomTrailing)
}

private struct FilesArt: View {
    private struct Item { let name, detail, icon: String; let fill: LinearGradient }
    private let items = [
        Item(name: "Beach.jpg", detail: "18 Jul 2026 · 3.1 MB", icon: "photo",
             fill: gradient(Color(red: 0.96, green: 0.64, blue: 0.36), Color(red: 0.91, green: 0.40, blue: 0.48))),
        Item(name: "Lighthouse.jpg", detail: "19 Jul 2026 · 2.7 MB", icon: "photo",
             fill: gradient(Color(red: 0.36, green: 0.71, blue: 0.96), Color(red: 0.17, green: 0.39, blue: 0.79))),
        Item(name: "Harbour.mov", detail: "20 Jul 2026 · 84 MB", icon: "play.fill",
             fill: gradient(Color(white: 0.11), Color(white: 0.2))),
        Item(name: "Tickets.pdf", detail: "12 Jul 2026 · 220 KB", icon: "doc.text.fill",
             fill: gradient(Color.accentColor.opacity(0.75), Color.accentColor)),
    ]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                Text("Summer 2026").font(.headline).padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 6)
                ForEach(items.indices, id: \.self) { i in
                    if i > 0 { Divider().padding(.leading, 60) }
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(items[i].fill)
                            .frame(width: 34, height: 34)
                            .overlay(Image(systemName: items[i].icon).font(.system(size: 14)).foregroundStyle(.white))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(items[i].name).font(.subheadline)
                            Text(items[i].detail).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            .frame(width: 280)
        }
    }
}

private struct BackupArt: View {
    private let tiles: [(Color, Color)] = [
        (Color(red: 0.96, green: 0.64, blue: 0.36), Color(red: 0.91, green: 0.40, blue: 0.48)),
        (Color(red: 0.49, green: 0.83, blue: 0.66), Color(red: 0.18, green: 0.62, blue: 0.44)),
        (Color(red: 0.36, green: 0.71, blue: 0.96), Color(red: 0.17, green: 0.39, blue: 0.79)),
        (Color(red: 0.78, green: 0.61, blue: 0.96), Color(red: 0.48, green: 0.31, blue: 0.84)),
        (Color(red: 0.96, green: 0.83, blue: 0.42), Color(red: 0.89, green: 0.60, blue: 0.18)),
        (Color(red: 0.60, green: 0.65, blue: 0.72), Color(red: 0.30, green: 0.34, blue: 0.41)),
    ]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(tiles.indices, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(gradient(tiles[i].0, tiles[i].1))
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
                .padding(6)
                HStack {
                    Text("Backup Automatically").font(.subheadline.weight(.semibold))
                    Spacer()
                    Capsule().fill(Color.green).frame(width: 46, height: 28)
                        .overlay(Circle().fill(.white).frame(width: 24, height: 24).padding(2), alignment: .trailing)
                }
                .padding(.horizontal, 14)
                Label("All photos are backed up", systemImage: "checkmark")
                    .font(.caption.weight(.semibold)).foregroundStyle(Color.green)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.green.opacity(0.12), in: Capsule())
                    .padding(.horizontal, 14).padding(.bottom, 14)
            }
            .frame(width: 270)
        }
    }
}

private struct AddressArt: View {
    var body: some View {
        VStack(spacing: 14) {
            row(icon: "house.fill", title: "Home", detail: "Wi-Fi at home", inUse: true)
            row(icon: "globe", title: "Away", detail: "Anywhere else", inUse: false).opacity(0.8)
        }
        .frame(width: 270)
    }

    private func row(icon: String, title: String, detail: String, inUse: Bool) -> some View {
        Card {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.12))
                    .frame(width: 34, height: 34)
                    .overlay(Image(systemName: icon).foregroundStyle(Color.accentColor))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(inUse ? "In use" : "Ready").font(.caption.weight(.semibold))
                    .foregroundStyle(inUse ? Color.white : Color.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(inUse ? Color.accentColor : Color(uiColor: .systemGray5), in: Capsule())
            }
            .padding(16)
        }
    }
}

private struct LockArt: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 40, style: .continuous)
            .fill(LinearGradient(colors: [Color.accentColor, Color(red: 0.23, green: 0.18, blue: 0.79)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 150, height: 150)
            .overlay(Image(systemName: "lock.fill").font(.system(size: 64)).foregroundStyle(.white))
            .shadow(color: Color.accentColor.opacity(0.4), radius: 25, y: 20)
    }
}
