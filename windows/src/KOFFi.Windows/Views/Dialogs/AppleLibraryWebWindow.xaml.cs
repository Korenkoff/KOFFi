using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Media;
using KOFFi.Core.Models;
using KOFFi.Core.Services;
using KOFFi.Core.State;
using KOFFi.Windows.Services;
using Microsoft.Web.WebView2.Core;
using Wpf.Ui.Appearance;
using Wpf.Ui.Controls;

namespace KOFFi.Windows.Views.Dialogs;

public partial class AppleLibraryWebWindow : FluentWindow
{
    private const int MaxCapturedPayloadChars = 10 * 1024 * 1024; // 10 MB IPC payload cap
    private const string PurchasesUrl = "https://reportaproblem.apple.com";
    private const string InvoicesUrl = "https://finance-app.itunes.apple.com/purchases";

    // Exact port of macOS AppleLibraryWebView interceptorJS adapted for WebView2 bridge (window.chrome.webview.postMessage)
    private const string InterceptorJs = """
    (function() {
      var host = (location.hostname || '').toLowerCase();
      if (host !== 'reportaproblem.apple.com' && host !== 'finance-app.itunes.apple.com') return;
      if (window.__koffiHooked) return;
      window.__koffiHooked = true;

      function send(payload) {
        try {
          if (window.chrome && window.chrome.webview && window.chrome.webview.postMessage) {
            window.chrome.webview.postMessage(payload);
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
        if (!text || typeof text !== 'string' || text.length < 20) return;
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
    """;

    private readonly AppState _state;
    private readonly AppleAccountProfile _account;
    private readonly SemaphoreSlim _captureGate = new(2, 2);
    private bool _webReady;
    private volatile bool _isClosed;

    public AppleLibraryWebWindow(AppState state, AppleAccountProfile account)
    {
        InitializeComponent();

        _state = state;
        _account = account;

        HeaderTitle.Text = $"Синхронизация «{account.Label}»";
        AccountEmailText.Text = account.Email;
        UpdateCapturedBadge(state.LibraryCount(account));

        Loaded += async (_, _) => await InitializeWebViewAsync();
        Closed += (_, _) =>
        {
            _isClosed = true;
            try { WebView.Dispose(); } catch { }
        };
    }

    private async Task InitializeWebViewAsync()
    {
        if (_isClosed) return;
        try
        {
            var profileDir = App.PlatformServices.GetWebViewProfileDir(_account.Id);
            Directory.CreateDirectory(profileDir);

            var env = await CoreWebView2Environment.CreateAsync(userDataFolder: profileDir);
            if (_isClosed) return;
            await WebView.EnsureCoreWebView2Async(env);
            if (_isClosed) return;

            var core = WebView.CoreWebView2;
            if (core is null) return;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.AreDefaultContextMenusEnabled = false;
            core.Settings.AreDevToolsEnabled = false;
            core.Settings.AreBrowserAcceleratorKeysEnabled = false;
            core.Settings.IsPasswordAutosaveEnabled = false;
            core.Settings.IsGeneralAutofillEnabled = false;

            await core.AddScriptToExecuteOnDocumentCreatedAsync(InterceptorJs);
            if (_isClosed) return;

            core.WebMessageReceived += Core_WebMessageReceived;
            core.NavigationStarting += Core_NavigationStarting;
            core.NavigationCompleted += Core_NavigationCompleted;
            core.NewWindowRequested += Core_NewWindowRequested;
            core.SourceChanged += (_, _) => SyncNavState();

            _webReady = true;
            core.Navigate(PurchasesUrl);
        }
        catch (Exception ex)
        {
            if (_isClosed) return;
            LoadingBar.Visibility = Visibility.Collapsed;
            WebViewErrorText.Text = $"Убедитесь, что установлен Microsoft Edge WebView2 Runtime.\nПодробности: {ex.Message}";
            WebViewErrorPanel.Visibility = Visibility.Visible;
        }
    }

    private static bool IsAllowedAppleNavigationUri(string? rawUri, out Uri? parsedUri)
    {
        parsedUri = null;
        if (string.IsNullOrWhiteSpace(rawUri) || !Uri.TryCreate(rawUri, UriKind.Absolute, out var uri))
            return false;

        parsedUri = uri;
        var scheme = uri.Scheme.ToLowerInvariant();
        if (scheme == "about")
            return string.Equals(rawUri, "about:blank", StringComparison.OrdinalIgnoreCase);

        if (scheme != "https")
            return false;

        var host = uri.Host.ToLowerInvariant();
        return host == "apple.com" || host.EndsWith(".apple.com", StringComparison.Ordinal) ||
               host == "icloud.com" || host.EndsWith(".icloud.com", StringComparison.Ordinal) ||
               host.EndsWith(".mzstatic.com", StringComparison.Ordinal) ||
               host.EndsWith(".cdn-apple.com", StringComparison.Ordinal);
    }

    private static bool IsTrustedPurchaseCaptureOrigin(string? sourceUri)
    {
        if (string.IsNullOrWhiteSpace(sourceUri) || !Uri.TryCreate(sourceUri, UriKind.Absolute, out var uri))
            return false;

        if (!string.Equals(uri.Scheme, "https", StringComparison.OrdinalIgnoreCase))
            return false;

        return string.Equals(uri.Host, "reportaproblem.apple.com", StringComparison.OrdinalIgnoreCase) ||
               string.Equals(uri.Host, "finance-app.itunes.apple.com", StringComparison.OrdinalIgnoreCase);
    }

    private void Core_NavigationStarting(object? sender, CoreWebView2NavigationStartingEventArgs e)
    {
        if (!IsAllowedAppleNavigationUri(e.Uri, out var uri))
        {
            e.Cancel = true;
            return;
        }

        if (uri is not null && string.Equals(uri.Scheme, "https", StringComparison.OrdinalIgnoreCase))
        {
            LoadingBar.Visibility = Visibility.Visible;
            SyncNavState(uri.Host);
        }
    }

    private void Core_NavigationCompleted(object? sender, CoreWebView2NavigationCompletedEventArgs e)
    {
        LoadingBar.Visibility = Visibility.Collapsed;
        SyncNavState();
    }

    private void Core_NewWindowRequested(object? sender, CoreWebView2NewWindowRequestedEventArgs e)
    {
        e.Handled = true;
        if (IsAllowedAppleNavigationUri(e.Uri, out var uri) &&
            uri is not null &&
            string.Equals(uri.Scheme, "https", StringComparison.OrdinalIgnoreCase))
        {
            WebView.CoreWebView2?.Navigate(uri.AbsoluteUri);
        }
    }

    private void Core_WebMessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        try
        {
            // Enforce strict native origin check on sender frame before parsing any JS bridge message
            if (!IsTrustedPurchaseCaptureOrigin(e.Source))
                return;

            var jsonMsg = e.WebMessageAsJson;
            if (string.IsNullOrEmpty(jsonMsg) || jsonMsg.Length > MaxCapturedPayloadChars)
                return;

            using var doc = JsonDocument.Parse(jsonMsg);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return;
            if (!doc.RootElement.TryGetProperty("body", out var bodyProp) || bodyProp.ValueKind != JsonValueKind.String)
                return;
            var rawJson = bodyProp.GetString();
            if (string.IsNullOrEmpty(rawJson) || rawJson.Length > MaxCapturedPayloadChars) return;

            var catalogSnapshot = _state.Catalog.ToList();
            _ = Task.Run(async () =>
            {
                await _captureGate.WaitAsync().ConfigureAwait(false);
                try
                {
                    var items = await AccountLibraryService.Shared.ExtractPurchasesFromCapturedJsonAsync(
                        rawJson, _account, catalogSnapshot).ConfigureAwait(false);
                    if (items.Count > 0)
                    {
                        await _state.Platform.InvokeOnUIAsync(() =>
                        {
                            var total = _state.IngestCapturedLibraryItems(items, _account);
                            if (!_isClosed && IsLoaded) UpdateCapturedBadge(total);
                        }).ConfigureAwait(false);
                    }
                }
                catch { }
                finally
                {
                    _captureGate.Release();
                }
            });
        }
        catch { }
    }

    private void SyncNavState(string? overrideHost = null)
    {
        BackBtn.IsEnabled = WebView.CoreWebView2?.CanGoBack == true;
        var host = overrideHost;
        if (string.IsNullOrEmpty(host) && Uri.TryCreate(WebView.CoreWebView2?.Source, UriKind.Absolute, out var uri))
        {
            host = uri.Host;
        }
        if (string.IsNullOrEmpty(host)) return;

        HostText.Text = host;
        var low = host.ToLowerInvariant();
        bool trusted = low == "apple.com" || low.EndsWith(".apple.com", StringComparison.Ordinal) || low.EndsWith(".icloud.com", StringComparison.Ordinal);
        var brush = (Brush)FindResource(trusted ? "KoffiSuccessBrush" : "TextFillColorSecondaryBrush");
        HostText.Foreground = brush;
        HostLockIcon.Foreground = brush;
    }

    private void UpdateCapturedBadge(int count)
    {
        if (count > 0)
        {
            CapturedCountText.Text = $"Найдено: {count}";
            CapturedBadge.Visibility = Visibility.Visible;
        }
        else
        {
            CapturedBadge.Visibility = Visibility.Collapsed;
        }
    }

    private void SourceMode_Click(object sender, RoutedEventArgs e)
    {
        if (!_webReady) return;
        var url = InvoicesModeRadio.IsChecked == true ? InvoicesUrl : PurchasesUrl;
        WebView.CoreWebView2?.Navigate(url);
    }

    private void BackBtn_Click(object sender, RoutedEventArgs e)
    {
        if (WebView.CoreWebView2?.CanGoBack == true) WebView.CoreWebView2.GoBack();
    }

    private void ReloadBtn_Click(object sender, RoutedEventArgs e) => WebView.CoreWebView2?.Reload();
    private void DoneBtn_Click(object sender, RoutedEventArgs e) => Close();
}
