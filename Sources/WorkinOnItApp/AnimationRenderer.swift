import AppKit
import UniformTypeIdentifiers
import WebKit
import WorkinOnItCore

@MainActor
final class AnimationRenderer {
    private static let rules = """
    [
      {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^saver-animation://package/"},"action":{"type":"ignore-previous-rules"}},
      {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
      {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}
    ]
    """

    private let resourceRules = Task { @MainActor in
        guard let compiled = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "saver-animation-local-v1", encodedContentRuleList: rules
        ) else { throw CocoaError(.featureUnsupported) }
        return compiled
    }

    func makeView(frame: NSRect, package: AnimationPackage) -> NSView {
        AnimationView(frame: frame, package: package, resourceRules: resourceRules)
    }
}

@MainActor
private final class AnimationView: NSView, WKNavigationDelegate {
    private let package: AnimationPackage

    init(frame: NSRect, package: AnimationPackage, resourceRules: Task<WKContentRuleList, any Error>) {
        self.package = package
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        autoresizingMask = [.width, .height]
        Task { [weak self] in
            do {
                let rules = try await resourceRules.value
                self?.load(rules: rules)
            } catch {
                self?.showLoadError()
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    private func load(rules: WKContentRuleList) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.userContentController.add(rules)
        configuration.setURLSchemeHandler(AnimationResources(package: package), forURLScheme: AnimationResources.scheme)

        let webView = WKWebView(frame: bounds, configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        webView.underPageBackgroundColor = .black
        webView.isHidden = true
        webView.navigationDelegate = self
        addSubview(webView)
        webView.load(URLRequest(url: AnimationResources.entryURL))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true, action.request.url == AnimationResources.entryURL else {
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.isHidden = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        showLoadError()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        webView.isHidden = true
        showLoadError()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.isHidden = true
        showLoadError()
    }

    private func showLoadError() {
        let label = NSTextField(labelWithString: "Failed to load animation")
        label.textColor = NSColor.white.withAlphaComponent(0.8)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}

@MainActor
private final class AnimationResources: NSObject, WKURLSchemeHandler {
    static let scheme = "saver-animation"
    static let entryURL = URL(string: "\(scheme)://package/\(AnimationPackage.entry)")!
    private static let contentPolicy = """
    default-src 'none'; script-src 'unsafe-inline' saver-animation:; style-src 'unsafe-inline' saver-animation:; img-src saver-animation: data: blob:; font-src saver-animation: data:; media-src saver-animation: data: blob:; worker-src blob:; base-uri 'none'; form-action 'none'
    """
    private let package: AnimationPackage

    init(package: AnimationPackage) {
        self.package = package
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        do {
            guard let url = task.request.url, url.scheme == Self.scheme, url.host == "package",
                  let path = Self.relativePath(for: url), let file = package.localFile(path)
            else { throw URLError(.fileDoesNotExist) }
            let mimeType = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": mimeType,
                "Content-Security-Policy": Self.contentPolicy,
            ])
            guard let response else { throw URLError(.badServerResponse) }
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            task.didReceive(response)
            task.didReceive(data)
            task.didFinish()
        } catch {
            task.didFailWithError(error)
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private static func relativePath(for url: URL) -> [String]? {
        let encoded = url.path(percentEncoded: true).dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        let decoded = encoded.compactMap { $0.removingPercentEncoding }
        return decoded.count == encoded.count ? decoded : nil
    }
}
