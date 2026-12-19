import SwiftUI
import WebKit

struct AppleLibraryWebSheet: View {
    @Environment(AppState.self) var state
    @Environment(\.dismiss) var dismiss

    let account: AppleAccountProfile

    @State private var sourceMode: Int = 0
    @State private var reloadTick: Int = 0
    @State private var goBackTick: Int = 0
    @State private var canGoBack: Bool = false
    @State private var currentHost: String = "reportaproblem.apple.com"
    @State private var isPageLoading: Bool = true
    @State private var capturedCount: Int = 0

    private var targetURL: URL {
        if sourceMode == 0 {
            return URL(string: "https://reportaproblem.apple.com")!
        } else {
            return URL(string: "https://finance-app.itunes.apple.com/purchases")!
        }
    }

    private var isTrustedAppleHost: Bool {
        let h = currentHost.lowercased()
        return h == "apple.com" || h.hasSuffix(".apple.com") || h.hasSuffix(".icloud.com")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Синхронизация «\(account.label)»")
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(account.email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("•")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9, weight: .semibold))
                            Text(currentHost)
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .foregroundStyle(isTrustedAppleHost ? KoffiPalette.successText : Color.secondary)
                    }
                }

                Spacer(minLength: 8)

                GlassSegmentedControl(
                    options: [0, 1],
                    selection: $sourceMode,
                    title: { $0 == 0 ? "Покупки" : "Счета" }
                )

                if capturedCount > 0 {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Найдено: \(capturedCount)")
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KoffiPalette.successText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .koffiGlassCapsule(tint: Color.green.opacity(0.22))
                }

                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            goBackTick += 1
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .help("Назад")
                        .koffiGlassIconButton()
                        .disabled(!canGoBack)

                        Button {
                            reloadTick += 1
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .help("Обновить страницу")
                        .koffiGlassIconButton()

                        Button("Готово") {
                            dismiss()
                        }
                        .keyboardShortcut(.defaultAction)
                        .koffiGlassButton(prominent: true)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ApplePurchasesWebView(
                account: account,
                url: targetURL,
                reloadTick: reloadTick,
                goBackTick: goBackTick,
                isLoading: $isPageLoading,
                canGoBack: $canGoBack,
                currentHost: $currentHost,
                onCapturedJSON: { rawJSON in
                    Task {
                        let items = await AccountLibraryService.shared.extractPurchasesFromCapturedJSON(
                            rawJSON,
                            account: account,
                            catalog: state.catalog
                        )
                        if !items.isEmpty {
                            let total = state.ingestCapturedLibraryItems(items, for: account)
                            withAnimation(.snappy(duration: 0.25)) {
                                capturedCount = total
                            }
                        }
                    }
                }
            )
            .id(account.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                if isPageLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isPageLoading)

            Divider()

            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("Прокрутите страницу вниз или выберите нужный год, чтобы подгрузить старые покупки. Вход сохраняется отдельно для каждого аккаунта.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 920, height: 680)
        .onAppear {
            capturedCount = state.libraryCount(for: account)
            currentHost = targetURL.host ?? "apple.com"
        }
    }
}

private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

struct ApplePurchasesWebView: NSViewRepresentable {
    let account: AppleAccountProfile
    let url: URL
    let reloadTick: Int
    let goBackTick: Int
    @Binding var isLoading: Bool
    @Binding var canGoBack: Bool
    @Binding var currentHost: String
    let onCapturedJSON: (String) -> Void

    static let interceptorJS = ###"""
    (function() {
      var host = (location.hostname || '').toLowerCase();
      if (host !== 'reportaproblem.apple.com' && host !== 'finance-app.itunes.apple.com') return;
      if (window.__koffiHooked) return;
      window.__koffiHooked = true;

      function send(payload) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.koffiCapture) {
            window.webkit.messageHandlers.koffiCapture.postMessage(payload);
          }
        } catch (e) {}
      }

      var seenPayloads = Object.create(null);
      var seenPayloadCount = 0;
      var seenLinkIds = Object.create(null);

      function quickSig(str) {
        var h = 2166136261;
        var step = Math.max(1, Math.floor(str.length / 256));
        for (var i = 0; i < str.length; i += step) {
          h ^= str.charCodeAt(i);
          h = (h * 16777619) >>> 0;
        }
        return str.length + ':' + h;
      }

      function maybeForwardJSON(url, text) {
        if (!text || typeof text !== 'string' || text.length < 20 || text.length > 10485760) return;
        var t = text.trim();
        if (t[0] !== '{' && t[0] !== '[') return;
        if (t.indexOf('adamId') !== -1 || t.indexOf('plis') !== -1 ||
            t.indexOf('purchases') !== -1 || t.indexOf('itemId') !== -1 ||
            t.indexOf('salableAdamId') !== -1 || t.indexOf('lineItems') !== -1 ||
            t.indexOf('localizedTitle') !== -1) {
          var sig = quickSig(t);
          if (seenPayloads[sig]) return;
          if (seenPayloadCount > 500) { seenPayloads = Object.create(null); seenPayloadCount = 0; }
          seenPayloads[sig] = true;
          seenPayloadCount++;
          send({ type: 'json', url: String(url || ''), body: t });
        }
      }

      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function() {
          var reqUrl = arguments[0];
          if (reqUrl && typeof reqUrl === 'object' && reqUrl.url) reqUrl = reqUrl.url;
          return origFetch.apply(this, arguments).then(function(resp) {
            try {
              resp.clone().text().then(function(txt) {
                maybeForwardJSON(reqUrl, txt);
              }).catch(function() {});
            } catch (e) {}
            return resp;
          });
        };
      }

      var origOpen = XMLHttpRequest.prototype.open;
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url) {
        this.__koffiUrl = url;
        return origOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function() {
        this.addEventListener('load', function() {
          try {
            if (!this.responseType || this.responseType === 'text' || this.responseType === 'json') {
              var txt = this.responseType === 'json' ? JSON.stringify(this.response) : this.responseText;
              maybeForwardJSON(this.__koffiUrl, txt);
            }
          } catch (e) {}
        });
        return origSend.apply(this, arguments);
      };

      var domTimer = null;
      function scanPage() {
        try {
          var scripts = document.querySelectorAll('script');
          for (var i = 0; i < scripts.length; i++) {
            var s = scripts[i].textContent || '';
            if (s.length > 40) maybeForwardJSON(location.href, s);
          }
          var links = document.querySelectorAll('a[href*="/id"]');
          var found = [];
          for (var j = 0; j < links.length; j++) {
            var m = links[j].href.match(/\/id(\d{6,12})/);
            if (m && !seenLinkIds[m[1]]) {
              seenLinkIds[m[1]] = true;
              found.push({ adamId: m[1], title: (links[j].textContent || '').trim() });
            }
          }
          if (found.length > 0) {
            send({ type: 'json', url: location.href, body: JSON.stringify({ purchases: found }) });
          }
        } catch (e) {}
      }

      var obs = new MutationObserver(function() {
        clearTimeout(domTimer);
        domTimer = setTimeout(scanPage, 900);
      });
      var obsAttached = false;
      function attachObserver() {
        if (obsAttached || !document.documentElement) return;
        obsAttached = true;
        obs.observe(document.documentElement, { childList: true, subtree: true });
      }
      document.addEventListener('DOMContentLoaded', function() {
        attachObserver();
        scanPage();
      });
      window.addEventListener('load', function() {
        attachObserver();
        scanPage();
      });
      attachObserver();
    })();
    """###

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isLoading: $isLoading,
            canGoBack: $canGoBack,
            currentHost: $currentHost,
            onCapturedJSON: onCapturedJSON
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: account.id)
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let ucc = WKUserContentController()
        let script = WKUserScript(
            source: Self.interceptorJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        ucc.addUserScript(script)
        ucc.add(WeakScriptMessageProxy(target: context.coordinator), name: "koffiCapture")
        config.userContentController = ucc

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

        context.coordinator.lastLoadedURL = url
        context.coordinator.lastReloadTick = reloadTick
        context.coordinator.lastGoBackTick = goBackTick
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onCapturedJSON = onCapturedJSON
        if context.coordinator.lastLoadedURL != url {
            context.coordinator.lastLoadedURL = url
            webView.load(URLRequest(url: url))
        }
        if context.coordinator.lastReloadTick != reloadTick {
            context.coordinator.lastReloadTick = reloadTick
            webView.reload()
        }
        if context.coordinator.lastGoBackTick != goBackTick {
            context.coordinator.lastGoBackTick = goBackTick
            if webView.canGoBack { webView.goBack() }
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "koffiCapture")
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        @Binding var isLoading: Bool
        @Binding var canGoBack: Bool
        @Binding var currentHost: String
        var onCapturedJSON: (String) -> Void
        var lastLoadedURL: URL?
        var lastReloadTick: Int = 0
        var lastGoBackTick: Int = 0

        init(
            isLoading: Binding<Bool>,
            canGoBack: Binding<Bool>,
            currentHost: Binding<String>,
            onCapturedJSON: @escaping (String) -> Void
        ) {
            self._isLoading = isLoading
            self._canGoBack = canGoBack
            self._currentHost = currentHost
            self.onCapturedJSON = onCapturedJSON
        }

        private static let trustedCaptureHosts: Set<String> = [
            "reportaproblem.apple.com",
            "finance-app.itunes.apple.com"
        ]
        private static let maxCapturedPayloadBytes = 10 * 1024 * 1024

        private func syncState(_ webView: WKWebView, loading: Bool? = nil) {
            let back = webView.canGoBack
            let currentURL = webView.url
            let host = currentURL?.host
            DispatchQueue.main.async {
                if let loading { self.isLoading = loading }
                self.canGoBack = back
                if let host, !host.isEmpty {
                    self.currentHost = host
                } else if let currentURL {
                    self.currentHost = currentURL.scheme ?? ""
                }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            let origin = message.frameInfo.securityOrigin
            guard origin.`protocol`.lowercased() == "https",
                  Self.trustedCaptureHosts.contains(origin.host.lowercased()) else {
                return
            }
            guard message.name == "koffiCapture",
                  let dict = message.body as? [String: Any],
                  let body = dict["body"] as? String,
                  body.utf8.count <= Self.maxCapturedPayloadBytes else { return }
            onCapturedJSON(body)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            syncState(webView, loading: true)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            syncState(webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            syncState(webView, loading: false)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            syncState(webView, loading: false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            syncState(webView, loading: false)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            if scheme == "about" {
                let raw = url.absoluteString.lowercased()
                let isSafeAbout = (raw == "about:blank" || raw == "about:srcdoc")
                decisionHandler(isSafeAbout ? .allow : .cancel)
                return
            }
            guard scheme == "https", let host = url.host?.lowercased() else {
                decisionHandler(.cancel)
                return
            }
            let allowed = host == "apple.com" || host.hasSuffix(".apple.com")
                || host == "icloud.com" || host.hasSuffix(".icloud.com")
                || host.hasSuffix(".mzstatic.com") || host.hasSuffix(".cdn-apple.com")
            decisionHandler(allowed ? .allow : .cancel)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }
    }
}
