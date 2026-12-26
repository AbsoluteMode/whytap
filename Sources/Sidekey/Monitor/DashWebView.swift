import SwiftUI
import WebKit

/// A self-contained document. The page never gets a scripting API, a base
/// directory, a network origin or access to Whytap's other web views.
struct DashWebView: NSViewRepresentable {
    let html: String
    var leadingDocument: String? = nil
    var onHeight: (CGFloat) -> Void = { _ in }
    var onSelection: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeWebView(frame: .zero)
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(html: html, leadingDocument: leadingDocument, onHeight: onHeight,
                                   webView: webView, onSelection: onSelection)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.navigationDelegate = nil
        webView.stopLoading()
        coordinator.onHeight = nil
        coordinator.onSelection = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        fileprivate var onHeight: ((CGFloat) -> Void)?
        fileprivate var onSelection: ((String) -> Void)?
        private var lastQuote = ""
        private var html: String?
        private var leadingDocument: String?
        private var revision = 0
        private var ready = false
        private var loadingShell = false

        func makeWebView(frame: NSRect) -> WKWebView {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            config.userContentController.add(self, contentWorld: .defaultClient, name: "dashHeight")
            let webView = DashPage(frame: frame, configuration: config)
            webView.navigationDelegate = self
            webView.allowsLinkPreview = false
            webView.underPageBackgroundColor = .windowBackgroundColor
            webView.alphaValue = 0
            return webView
        }

        func update(html: String, leadingDocument: String? = nil, onHeight: @escaping (CGFloat) -> Void,
                    webView: WKWebView, onSelection: ((String) -> Void)? = nil) {
            self.onHeight = onHeight
            let observingChanged = (self.onSelection == nil) != (onSelection == nil)
            self.onSelection = onSelection
            if observingChanged {
                let controller = webView.configuration.userContentController
                if onSelection != nil {
                    controller.add(self, contentWorld: .defaultClient, name: "dashSelection")
                } else {
                    controller.removeScriptMessageHandler(forName: "dashSelection", contentWorld: .defaultClient)
                    lastQuote = ""
                }
            }
            guard observingChanged || self.html != html || self.leadingDocument != leadingDocument else { return }
            self.html = html
            self.leadingDocument = leadingDocument
            revision += 1
            if ready {
                render(webView)
            } else if !loadingShell {
                loadingShell = true
                webView.loadHTMLString(Self.shell, baseURL: nil)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard loadingShell, action.navigationType == .other, action.targetFrame?.isMainFrame == true,
                  action.request.url?.absoluteString == "about:blank" else { return .cancel }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loadingShell = false
            ready = true
            render(webView)
        }

        private func render(_ webView: WKWebView) {
            guard let html else { return }
            let arguments: [String: Any] = ["source": html, "leading": leadingDocument ?? "", "revision": revision,
                                            "observeSelection": onSelection != nil]
            webView.callAsyncJavaScript(Self.display, arguments: arguments,
                                        in: nil, in: .defaultClient) { [weak self, weak webView, revision] result in
                guard let self, let webView, self.revision == revision else { return }
                if case .failure = result { self.fail(webView) }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            if message.name == "dashSelection" {
                guard let onSelection, let pair = message.body as? [Any], pair.count == 2,
                      pair[0] as? Int == revision, let text = pair[1] as? String else { return }
                let quote = String(text.unicodeScalars.prefix(500))
                guard quote != lastQuote else { return }
                lastQuote = quote
                onSelection(quote)
                return
            }
            guard message.name == "dashHeight", let pair = message.body as? [NSNumber], pair.count == 2,
                  pair[0].intValue == revision, pair[1].doubleValue.isFinite, pair[1].doubleValue > 0 else { return }
            (message.webView as? DashPage)?.failureLabel?.removeFromSuperview()
            message.webView?.alphaValue = 1
            onHeight?(CGFloat(pair[1].doubleValue))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail(webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            fail(webView)
        }

        private func fail(_ webView: WKWebView) {
            guard let view = webView as? DashPage else { return }
            ready = false
            loadingShell = false
            revision += 1
            if !lastQuote.isEmpty {
                lastQuote = ""
                onSelection?("")
            }
            view.alphaValue = 1
            view.showFailure()
        }

        // Load only this trusted shell. Even a malformed document cannot insert
        // a resource hint before the content policy or change the base URL.
        private static let shell = """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none';
          style-src 'unsafe-inline'; img-src data:; font-src data:">
        <style>:where(html){color-scheme:light dark}:where(body){margin:0;font-family:system-ui}</style>
        <body></body>
        """

        // Pass the snapshot as data, never as script text. Discard navigations,
        // resource hints and file controls in an inert document before adoption.
        // Stylesheets, inline SVG and native details/checkbox state stay local.
        private static let display = """
        function parse(markup) {
            const page = new DOMParser().parseFromString(markup, "text/html");
            page.querySelectorAll("script,link,meta,base,iframe,frame,frameset,object,embed,audio,video,input[type=file]")
                .forEach(node => node.remove());
            page.querySelectorAll("a,area").forEach(node => {
                for (const key of ["href", "xlink:href", "ping", "target", "download"]) node.removeAttribute(key);
            });
            page.querySelectorAll("[contenteditable],[autofocus]").forEach(node => {
                node.removeAttribute("contenteditable");
                node.removeAttribute("autofocus");
            });
            return page;
        }
        const page = parse(source);
        // Older files may include both a complete layout and structured notes.
        // Place the layout first in an isolated style scope, with one scrollbar
        // and the same offline policy for both parts.
        const artwork = leading ? parse(leading) : null;
        const previous = artwork ? document.body.firstElementChild?.shadowRoot : document;
        // A live refresh can reorder sections. Only the same disclosure ID
        // in this board carries the reader's choice into the next document.
        let focusedSummary;
        for (const details of (artwork || page).querySelectorAll("details[id]")) {
            const prior = previous?.getElementById(details.id);
            if (!(prior instanceof HTMLDetailsElement)) continue;
            details.open = prior.open;
            if (previous.activeElement === prior.querySelector(":scope > summary")) {
                focusedSummary = details.querySelector(":scope > summary");
            }
        }
        const root = document.documentElement;
        window.dashObserver?.disconnect();
        for (const attr of root.getAttributeNames()) root.removeAttribute(attr);
        for (const attr of page.documentElement.attributes) {
            if (!attr.name.startsWith("on")) root.setAttribute(attr.name, attr.value);
        }
        document.head.querySelectorAll("style:not(:first-of-type)").forEach(node => node.remove());
        for (const style of page.head.querySelectorAll("style")) document.head.append(style);
        document.body.replaceWith(page.body || document.createElement("body"));
        if (artwork) {
            const host = document.createElement("article");
            host.style.contain = "layout paint style";
            document.body.prepend(host);
            const shadow = host.attachShadow({mode: "open"});
            const defaults = document.createElement("style");
            defaults.textContent = ":where(body) { margin: 0; font-family: system-ui }";
            shadow.append(defaults, artwork.documentElement);
            // The imported html element is no longer the document root.
            function scope(rules) {
                for (const rule of rules) {
                    if (rule.selectorText?.includes(":root")) {
                        rule.selectorText = rule.selectorText.replaceAll(":root", "html");
                    }
                    if (rule.cssRules) scope(rule.cssRules);
                }
            }
            for (const sheet of shadow.styleSheets) scope(sheet.cssRules);
            // Out-of-flow artwork can have no intrinsic height. Give it a
            // responsive viewport so it cannot disappear behind the notes.
            if (!host.offsetHeight) {
                host.style.aspectRatio = "16 / 9";
                host.style.overflow = "auto";
            }
        }
        focusedSummary?.focus({preventScroll: true});
        let lastHeight, lastWidth, lastViewport;
        function measure() {
            const height = Math.max(1, root.offsetHeight, document.body.scrollHeight);
            // A host resize must not make a 100vh + padding layout grow forever.
            const resizing = innerWidth === lastWidth && innerHeight !== lastViewport;
            lastWidth = innerWidth;
            lastViewport = innerHeight;
            const changed = height !== lastHeight;
            lastHeight = height;
            if (changed && !resizing) window.webkit.messageHandlers.dashHeight.postMessage([revision, height]);
        }
        window.onresize = measure;
        document.body.addEventListener("toggle", measure, true);
        window.dashObserver = new ResizeObserver(measure);
        window.dashObserver.observe(root);
        window.dashObserver.observe(document.body);
        measure();

        // The listener lives in the isolated client world. Only selected prose
        // can become a quote. A focused or selected form field vetoes the range.
        document.onselectionchange = null;
        if (observeSelection) {
            const shadow = artwork ? document.body.firstElementChild.shadowRoot : null;
            const controls = "input, textarea, select";
            const fields = [document, shadow].filter(Boolean)
                .flatMap(scope => [...scope.querySelectorAll(controls)]);
            function report(text) {
                window.webkit.messageHandlers.dashSelection?.postMessage([revision, text]);
            }
            report("");
            document.onselectionchange = () => {
                const active = shadow?.activeElement || document.activeElement;
                const selection = window.getSelection();
                if (!selection?.rangeCount || active?.closest(controls) ||
                    fields.some(field => selection.containsNode(field, true))) {
                    report("");
                    return;
                }
                // String(selection) follows visible text across formatting, even
                // when WebKit retargets a shadow range to its containing host.
                let quote = "", count = 0;
                for (const character of String(selection).trim()) {
                    if (++count > 500) break;
                    quote += character;
                }
                report(quote);
            };
        }
        """
    }
}

private final class DashPage: WKWebView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }

    weak var failureLabel: NSTextField?

    func showFailure() {
        guard failureLabel == nil else { return }
        let label = NSTextField(labelWithString: "Couldn’t display this Dash. Close it and try again.")
        label.translatesAutoresizingMaskIntoConstraints = false
        label.alignment = .center
        label.maximumNumberOfLines = 0
        addSubview(label)
        failureLabel = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
}
