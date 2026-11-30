import SwiftUI

@main
struct TalonApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var session = Session()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
                .environmentObject(PhotoBackup.shared)
                .environmentObject(Pro.shared)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var backup: PhotoBackup
    @Environment(\.scenePhase) private var phase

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
            .sheet(isPresented: $session.cloudflarePrompt) {
                if let url = session.account?.server {
                    CloudflareSignIn(server: url) { cookie, expires in
                        var a = session.access
                        a.cookie = cookie
                        a.cookieExpires = expires
                        session.setAccess(a)
                    }
                }
            }
            .onChange(of: phase) { p in
                guard backup.automatic, !backup.folder.isEmpty else { return }
                // new photos when the app opens; and iOS may wake the app later (while charging)
                if p == .active { backup.start(client) }
                if p == .background { BackgroundBackup.schedule() }
            }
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
