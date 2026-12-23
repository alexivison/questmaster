import QuestmasterCore
import SwiftUI
import WebKit

/// Compiles the remote-content blocker. The app uses WebKit's store; a render preview injects one that fails.
protocol ArtifactRuleListCompiling {
    func compileRuleList(
        identifier: String,
        encodedRules: String,
        completion: @escaping (WKContentRuleList?, Error?) -> Void
    )
}

struct WebKitRuleListCompiler: ArtifactRuleListCompiling {
    func compileRuleList(
        identifier: String,
        encodedRules: String,
        completion: @escaping (WKContentRuleList?, Error?) -> Void
    ) {
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: identifier,
            encodedContentRuleList: encodedRules,
            completionHandler: completion
        )
    }
}

struct ArtifactWebView: NSViewRepresentable {
    var artifact: ArtifactReference
    var reloadNonce: Int = 0
    var decideNavigation: (URL?, Bool) -> ArtifactNavigationDecision
    var openExternal: (URL) -> Void
    var onLoadingChange: (Bool) -> Void
    /// Called with the compile error when the remote-content blocker fails; the page is then not loaded.
    var onRuleListFailure: (String) -> Void
    var ruleListCompiler: any ArtifactRuleListCompiling = WebKitRuleListCompiler()

    func makeCoordinator() -> Coordinator {
        Coordinator(
            decideNavigation: decideNavigation,
            openExternal: openExternal,
            onLoadingChange: onLoadingChange,
            onRuleListFailure: onRuleListFailure,
            ruleListCompiler: ruleListCompiler
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController.addUserScript(Self.scrollbarHidingScript)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.observeLoading(webView)
        return webView
    }

    /// `WKWebView` draws its own scrollbar inside the web content layer — there's no AppKit
    /// `NSScrollView` between it and the gutter, so `hideScroller(on:)` doesn't reach it. Injecting
    /// CSS at document-start hides the WebKit-rendered track and thumb (and the width it reserves)
    /// before first paint, without touching `overflow`, so wheel, trackpad, and any script-driven
    /// scrolling the page does are unaffected.
    ///
    /// Only the outer document's own scrollbar — the one DockPane's j/k actually scrolls — is
    /// targeted: `forMainFrameOnly` keeps this out of embedded iframes, and the selector is scoped
    /// to `html`/`body` rather than the bare `::-webkit-scrollbar` (which matches every scrollable
    /// element), so an artifact's own scrollable panels keep their scrollbar as their only visual
    /// scroll affordance.
    ///
    /// A bare `data-` attribute selector only ties, specificity-wise, with an ordinary class-based
    /// artifact rule (e.g. `html.report::-webkit-scrollbar{width:16px!important}`) — and since the
    /// artifact's own stylesheet loads after this injection, a tie goes to the artifact, not to us.
    /// `:not(#__qm_no_scrollbar__)` is the standard specificity hack: `:not()` counts the
    /// specificity of its own argument, so a `:not()` of an id — one guaranteed never to match any
    /// real element — makes the whole selector carry id-level weight, which beats an ordinary
    /// class- or attribute-based artifact rule regardless of load order, `!important` included. (An
    /// artifact rule that itself reaches id-level specificity would still win; that's rare enough
    /// not to be worth guarding against here.)
    private static let scrollbarHidingScript = WKUserScript(
        source: """
        (function() {
            document.documentElement.setAttribute('data-qm-no-scrollbar', '');
            var style = document.createElement('style');
            style.textContent =
                'html:not(#__qm_no_scrollbar__)[data-qm-no-scrollbar]::-webkit-scrollbar,' +
                'html:not(#__qm_no_scrollbar__)[data-qm-no-scrollbar] body::-webkit-scrollbar' +
                '{width:0!important;height:0!important;background:transparent!important}' +
                'html:not(#__qm_no_scrollbar__)[data-qm-no-scrollbar]{scrollbar-width:none}';
            document.documentElement.appendChild(style);
        })();
        """,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
    )

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(
            artifact: artifact,
            in: webView,
            reloadNonce: reloadNonce,
            decideNavigation: decideNavigation,
            openExternal: openExternal,
            onLoadingChange: onLoadingChange,
            onRuleListFailure: onRuleListFailure
        )
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var decideNavigation: (URL?, Bool) -> ArtifactNavigationDecision
        var openExternal: (URL) -> Void
        var onLoadingChange: (Bool) -> Void
        var onRuleListFailure: (String) -> Void
        var loadedPath: String?
        private var loadingObservation: NSKeyValueObservation?
        private let watcher = ArtifactFileWatcher()
        private var pendingPath: String?
        private var pendingScrollY: Double?
        private var contentRuleListInstallStarted = false
        private var contentRuleListReady = false
        private var reloadNonce = 0
        private let ruleListCompiler: any ArtifactRuleListCompiling

        init(
            decideNavigation: @escaping (URL?, Bool) -> ArtifactNavigationDecision,
            openExternal: @escaping (URL) -> Void,
            onLoadingChange: @escaping (Bool) -> Void,
            onRuleListFailure: @escaping (String) -> Void,
            ruleListCompiler: any ArtifactRuleListCompiling
        ) {
            self.decideNavigation = decideNavigation
            self.openExternal = openExternal
            self.onLoadingChange = onLoadingChange
            self.onRuleListFailure = onRuleListFailure
            self.ruleListCompiler = ruleListCompiler
        }

        deinit {
            stop()
        }

        func update(
            artifact: ArtifactReference,
            in webView: WKWebView,
            reloadNonce: Int,
            decideNavigation: @escaping (URL?, Bool) -> ArtifactNavigationDecision,
            openExternal: @escaping (URL) -> Void,
            onLoadingChange: @escaping (Bool) -> Void,
            onRuleListFailure: @escaping (String) -> Void
        ) {
            self.decideNavigation = decideNavigation
            self.openExternal = openExternal
            self.onLoadingChange = onLoadingChange
            self.onRuleListFailure = onRuleListFailure
            pendingPath = artifact.path

            if reloadNonce != self.reloadNonce {
                self.reloadNonce = reloadNonce
                // Manual refresh: reload the current artifact even though its path
                // is unchanged, preserving scroll like the file watcher does.
                if contentRuleListReady, loadedPath == artifact.path {
                    reloadPreservingScroll(in: webView, path: artifact.path)
                    return
                }
                loadedPath = nil
            }

            installNetworkBlockerIfNeeded(on: webView)
        }

        func stop() {
            watcher.stop()
            pendingPath = nil
            loadedPath = nil
            pendingScrollY = nil
            loadingObservation = nil
        }

        func observeLoading(_ webView: WKWebView) {
            loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
                // WebKit can report this during updateNSView; update SwiftUI on the next turn.
                DispatchQueue.main.async { [weak self, weak webView] in
                    guard let self, let webView, self.loadingObservation != nil else { return }
                    self.onLoadingChange(webView.isLoading)
                }
            }
        }

        private func installNetworkBlockerIfNeeded(on webView: WKWebView) {
            guard !contentRuleListReady else {
                loadPendingArtifact(in: webView)
                return
            }
            guard !contentRuleListInstallStarted else {
                return
            }

            contentRuleListInstallStarted = true
            ruleListCompiler.compileRuleList(
                identifier: ArtifactWebSecurity.contentRuleIdentifier,
                encodedRules: ArtifactWebSecurity.remoteBlockRuleList
            ) { [weak self, weak webView] ruleList, error in
                DispatchQueue.main.async {
                    guard let self, let webView else {
                        return
                    }
                    guard let ruleList else {
                        // Fail closed: the page stays unloaded and the viewer says why. The install is not retried here;
                        // the viewer drops this view and a new one (a new artifact or a refresh) asks again.
                        self.onRuleListFailure(error?.localizedDescription ?? "unknown error")
                        return
                    }
                    webView.configuration.userContentController.add(ruleList)
                    self.contentRuleListReady = true
                    self.loadPendingArtifact(in: webView)
                }
            }
        }

        private func loadPendingArtifact(in webView: WKWebView) {
            guard contentRuleListReady,
                  let path = pendingPath,
                  loadedPath != path else {
                return
            }
            loadArtifact(path: path, in: webView, restoringScrollY: nil)
        }

        private func loadArtifact(path: String, in webView: WKWebView, restoringScrollY scrollY: Double?) {
            loadedPath = path
            pendingScrollY = scrollY
            let url = URL(fileURLWithPath: path)
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            watcher.start(path: path) { [weak self, weak webView] in
                guard let self,
                      let webView,
                      self.loadedPath == path else {
                    return
                }
                self.reloadPreservingScroll(in: webView, path: path)
            }
        }

        private func reloadPreservingScroll(in webView: WKWebView, path: String) {
            webView.evaluateJavaScript("window.scrollY || window.pageYOffset || 0") { [weak self, weak webView] result, _ in
                guard let self,
                      let webView,
                      self.loadedPath == path else {
                    return
                }
                let scrollY = (result as? NSNumber)?.doubleValue ?? 0
                self.loadArtifact(path: path, in: webView, restoringScrollY: scrollY)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let userInitiated = navigationAction.navigationType == .linkActivated
            switch decideNavigation(navigationAction.request.url, userInitiated) {
            case .allowFile:
                decisionHandler(.allow)
            case .openExternal(let url):
                openExternal(url)
                decisionHandler(.cancel)
            case .block:
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let scrollY = pendingScrollY else {
                return
            }
            pendingScrollY = nil
            let clampedScrollY = max(0, scrollY)
            guard clampedScrollY.isFinite else {
                return
            }
            webView.evaluateJavaScript("window.scrollTo(0, \(clampedScrollY))") { _, _ in }
        }
    }
}

enum ArtifactWebSecurity {
    static let contentRuleIdentifier = "questmaster-artifact-block-remote-v1"
    // Artifact reports often use CDN-backed presentation libraries. Keep
    // passive external navigations and raw network channels blocked, but allow
    // resources such as scripts, stylesheets, fonts, and images to render.
    static let remoteBlockRuleList = """
    [{
      "trigger": {
        "url-filter": "https?://.*",
        "resource-type": ["raw", "document", "ping"]
      },
      "action": {
        "type": "block"
      }
    }]
    """
}
