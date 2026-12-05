import AppIntents
import SwiftUI

@main
struct TalonApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var session = Session()

    init() {
        // makes "Backup Photos with Talon" show up in the Shortcuts app right after installing
        TalonShortcuts.updateAppShortcutParameters()
        // the sign-in, also for "Save to Talon" in the Share sheet (once, from earlier versions)
        Keychain.shareSaved()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(PhotoBackup.shared)
                .environmentObject(Pro.shared)
                // Talon in the Files app while signed in
                .onAppear { FilesDomain.update(signedIn: session.account != nil) }
                .onChange(of: session.account) { a in FilesDomain.update(signedIn: a != nil) }
            #if SCREENSHOTS
                .onAppear { ScreenshotSignIn.apply(session) }
            #endif
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var backup: PhotoBackup
    @Environment(\.scenePhase) private var phase
    @AppStorage(Onboarding.key) private var onboarded = false

    var body: some View {
        if let client = session.client {
            TabView {
                NavigationStack { FolderView(path: [], title: "Files") }
                    .tabItem { Label("Files", systemImage: "folder") }
                NavigationStack { PhotoBackupView() }
                    .tabItem { Label("Photos", systemImage: "photo.on.rectangle.angled") }
                NavigationStack { SettingsView() }
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }
            .environment(\.dav, client)
            .sheet(isPresented: $session.signInPrompt) {
                if let url = session.gateURL ?? session.account?.awayAddress ?? session.account?.server {
                    GateSignIn(server: url) { cookie, expires in
                        var a = session.access
                        a.cookie = cookie
                        a.cookieExpires = expires
                        session.setAccess(a)
                        if backup.problem == .signIn { backup.setProblem(nil) }
                    }
                }
            }
            .background(
                Color.clear.sheet(isPresented: $session.passwordPrompt) { PasswordSheet() }
            )
            .onAppear { Notifier.resetSummary() }
            .onChange(of: phase) { p in
                if p == .active {
                    Notifier.resetSummary()
                    FilesDomain.refresh()
                    // new photos when the app opens, over the address that answers now (home or away)
                    Task {
                        _ = await session.settleRoute()
                        if backup.automatic, !backup.folder.isEmpty, let c = session.client { backup.start(c) }
                    }
                }
                if p == .background {
                    // a backup in progress goes on in the background, handed to iOS
                    if backup.running { backup.handOff() }
                    // and iOS may wake the app later (while charging) for new photos
                    if backup.automatic, !backup.folder.isEmpty { BackgroundBackup.schedule() }
                }
            }
        } else if !onboarded {
            OnboardingView { withAnimation { onboarded = true } }
        } else {
            NavigationStack { ConnectView() }
        }
    }
}

private struct DavKey: EnvironmentKey {
    static let defaultValue: DavClient? = nil
}

extension EnvironmentValues {
    var dav: DavClient? {
        get { self[DavKey.self] }
        set { self[DavKey.self] = newValue }
    }
}
