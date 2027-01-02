import SwiftUI
import WebKit

struct InstallationDesigner: View {
    let link: InstallationLaunch
    @Environment(\.dismiss) private var dismiss
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        NavigationStack {
            ZStack {
                if failed {
                    ContentUnavailableView("Couldn’t open Sprinkler Designer", systemImage: "exclamationmark.triangle",
                        description: Text("Return to Radar and reopen Full Installation for a fresh session."))
                } else {
                    DesignerBrowser(link: link, loading: $loading, failed: $failed, finished: { dismiss() })
                    if loading { ProgressView("Opening design…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
                }
            }
            .navigationTitle("Sprinkler Designer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Return to Radar") { dismiss() }
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct DesignerBrowser: UIViewRepresentable {
    let link: InstallationLaunch
    @Binding var loading: Bool
    @Binding var failed: Bool
    let finished: () -> Void

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        var request = URLRequest(url: link.url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "x-radar-native")
        request.httpBody = Data(("ticket=" + link.ticket).utf8)
        view.load(request)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        let parent: DesignerBrowser
        private var linked = false
        init(_ parent: DesignerBrowser) { self.parent = parent }

        // Designer clears this ephemeral cookie after Add to Radar succeeds.
        // This only requests a refresh. Radar's saved option is the source of truth.
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            cookieStore.getAllCookies { [weak self] cookies in
                guard let self else { return }
                let active = cookies.contains { $0.name == "__Host-radar-install" && $0.domain == "designer.stormsprinklers.com" }
                let ended = self.linked && !active
                self.linked = active
                if ended { self.parent.finished() }
            }
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(InstallationLaunch.permits(action.request.url) ? .allow : .cancel)
        }

        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 400 {
                parent.failed = true
                decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
            cookiesDidChange(in: view.configuration.websiteDataStore.httpCookieStore)
        }
        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { parent.failed = true }
        }
        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { parent.failed = true }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { parent.failed = true }
    }
}
