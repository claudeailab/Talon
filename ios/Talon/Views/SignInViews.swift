import SwiftUI
import WebKit

/// The sign-in page of whatever service stands in front of the NAS (an identity-aware proxy:
/// Cloudflare Access, Authentik, Authelia…). Shown when the NAS answers with a redirect to a
/// login page. When the page leads back to the NAS, the app keeps the cookies it got for the
/// NAS's address and sends them along until the provider ends that session.
struct GateSignIn: View {
    let server: URL
    let onDone: (_ cookies: String, _ expires: Date?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("Your NAS is behind a sign-in page. Sign in to continue; Talon keeps the sign-in until your provider ends it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                GateWebView(server: server, loading: $loading) { cookies, expires in
                    onDone(cookies, expires)
                    dismiss()
                }
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) { if loading { ProgressView().padding() } }
            }
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

private struct GateWebView: UIViewRepresentable {
    let server: URL
    @Binding var loading: Bool
    let onCookies: (String, Date?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()                 // a fresh sign-in each time
        let web = WKWebView(frame: .zero, configuration: cfg)
        // some identity providers refuse embedded browsers; present as Safari
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.load(URLRequest(url: server))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let parent: GateWebView
        private var done = false

        init(_ parent: GateWebView) { self.parent = parent }

        /// a page of the NAS itself has loaded: the sign-in is through. Keep the cookies for its address.
        private func finishIfBack(_ webView: WKWebView) {
            let host = parent.server.host?.lowercased() ?? ""
            guard !done, webView.url?.host?.lowercased() == host else { return }
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                let mine = cookies.filter { host.hasSuffix($0.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) }
                guard !self.done, !mine.isEmpty else { return }
                self.done = true
                let header = mine.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                let expires = mine.compactMap(\.expiresDate).min()
                DispatchQueue.main.async { self.parent.onCookies(header, expires) }
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { parent.loading = true }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
            finishIfBack(webView)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { parent.loading = false }

        /// sign-in pages that open a new window: keep them in this one
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            webView.load(navigationAction.request)
            return nil
        }
    }
}
