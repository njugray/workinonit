import AppKit
import UniformTypeIdentifiers
import WebKit
import WorkinOnItCore

@MainActor
protocol AnimationSurface: AnyObject {
    var view: NSView { get }
    func invalidate()
}

@MainActor
final class AnimationRenderer {
    private static let throttleInterval: Duration = .milliseconds(200)
    private static let themeStateKeyPrefix = "themeState."
    private static let rules = """
    [
      {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^saver-animation://package/"},"action":{"type":"ignore-previous-rules"}},
      {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
      {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}
    ]
    """

    private final class WeakView {
        weak var value: AnimationView?
        init(_ value: AnimationView) { self.value = value }
    }

    private let hostVersion: String
    private let clock = ContinuousClock()
    private var latestPayload: EncodedStatusPayload = .empty()
    private var lastBroadcastTime: ContinuousClock.Instant?
    private var lastBroadcastOverall: OverallStatus = .noSource
    private var lastBroadcastBytes: Data?
    private var pendingThrottleTask: Task<Void, Never>?
    private var activeViews: [ObjectIdentifier: WeakView] = [:]
    private var themeStates: [String: String] = [:]

    private let resourceRules = Task { @MainActor in
        guard let compiled = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "saver-animation-local-v1", encodedContentRuleList: rules
        ) else { throw CocoaError(.featureUnsupported) }
        return compiled
    }

    init(hostVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev") {
        self.hostVersion = hostVersion
    }

    func makeSurface(
        frame: NSRect,
        screen: DisplayGeometry,
        displays: DisplayTopology,
        preferences: ThemePreferences = .default,
        package: AnimationPackage
    ) -> any AnimationSurface {
        let packageID = package.id
        let view = AnimationView(
            frame: frame,
            screen: screen,
            displays: displays,
            preferences: preferences,
            package: package,
            hostVersion: hostVersion,
            resourceRules: resourceRules,
            currentPayloadProvider: { [weak self] in self?.latestPayload ?? .empty() },
            currentThemeStateProvider: { [weak self] in self?.storedThemeState(for: packageID) },
            onThemeStateUpdate: { [weak self] senderID, json in
                self?.handleThemeStateUpdate(json, for: packageID, from: senderID)
            },
            onInvalidate: { [weak self] id in self?.activeViews.removeValue(forKey: id) }
        )
        activeViews[ObjectIdentifier(view)] = WeakView(view)
        return view
    }

    func publishStatus(_ snapshot: AgentStatusSnapshot) {
        guard let payload = try? EncodedStatusPayload.encode(snapshot) else { return }
        publishStatus(payload)
    }

    func publishStatus(_ payload: EncodedStatusPayload) {
        latestPayload = payload
        pruneReleasedViews()
        guard !activeViews.isEmpty else { return }
        if payload.jsonData == lastBroadcastBytes { return }

        let now = clock.now
        let isUrgentTransition = payload.overallState != lastBroadcastOverall
        let elapsedSinceLast = lastBroadcastTime.map { now - $0 }

        if isUrgentTransition || elapsedSinceLast == nil || elapsedSinceLast! >= Self.throttleInterval {
            pendingThrottleTask?.cancel()
            pendingThrottleTask = nil
            broadcastNow(payload, at: now)
        } else if pendingThrottleTask == nil {
            let remaining = Self.throttleInterval - elapsedSinceLast!
            pendingThrottleTask = Task { [weak self] in
                try? await Task.sleep(for: remaining)
                guard !Task.isCancelled, let self else { return }
                self.pendingThrottleTask = nil
                self.broadcastNow(self.latestPayload, at: self.clock.now)
            }
        }
    }

    func stopAll() {
        pendingThrottleTask?.cancel()
        pendingThrottleTask = nil
        let views = activeViews.values.compactMap(\.value)
        activeViews.removeAll()
        views.forEach { $0.invalidate() }
    }

    private func storedThemeState(for packageID: String) -> String? {
        if let cached = themeStates[packageID] {
            return cached
        }
        if let saved = UserDefaults.standard.string(forKey: Self.themeStateKeyPrefix + packageID),
           !saved.isEmpty {
            themeStates[packageID] = saved
            return saved
        }
        return nil
    }

    private func handleThemeStateUpdate(_ json: String, for packageID: String, from senderID: ObjectIdentifier) {
        guard json.utf8.count <= 8192 else { return }
        themeStates[packageID] = json
        UserDefaults.standard.set(json, forKey: Self.themeStateKeyPrefix + packageID)
        pruneReleasedViews()
        for (id, box) in activeViews where id != senderID {
            guard let target = box.value, target.packageID == packageID else { continue }
            target.enqueueThemeState(json)
        }
    }

    private func broadcastNow(_ payload: EncodedStatusPayload, at instant: ContinuousClock.Instant) {
        pruneReleasedViews()
        guard !activeViews.isEmpty else { return }
        lastBroadcastTime = instant
        lastBroadcastOverall = payload.overallState
        lastBroadcastBytes = payload.jsonData
        for box in activeViews.values {
            box.value?.enqueueStatus(payload)
        }
    }

    private func pruneReleasedViews() {
        activeViews = activeViews.filter { $0.value.value != nil }
    }
}

@MainActor
private final class WeakThemeStateHandler: NSObject, WKScriptMessageHandler {
    weak var owner: AnimationView?

    init(owner: AnimationView) {
        self.owner = owner
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == AnimationBridgeScript.themeStateMessageName,
              let dict = message.body as? [String: Any],
              let token = dict["token"] as? String,
              let json = dict["json"] as? String
        else { return }
        owner?.receiveThemeStateMessage(token: token, json: json)
    }
}

@MainActor
private final class AnimationView: NSView, AnimationSurface, WKNavigationDelegate {
    private enum LoadState {
        case preparing
        case loading(injectedRevision: UInt64)
        case ready(deliveredRevision: UInt64)
        case failed
        case tornDown
    }

    var view: NSView { self }
    var packageID: String { package.id }

    private let screen: DisplayGeometry
    private let displays: DisplayTopology
    private let preferences: ThemePreferences
    private let package: AnimationPackage
    private let hostVersion: String
    private let currentPayloadProvider: () -> EncodedStatusPayload
    private let currentThemeStateProvider: () -> String?
    private let onThemeStateUpdate: (ObjectIdentifier, String) -> Void
    private let onInvalidate: (ObjectIdentifier) -> Void

    private var webView: WKWebView?
    private var bridgeToken = UUID().uuidString
    private var state: LoadState = .preparing
    private var loadTask: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?
    private var themeStatePushTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var isPushing = false
    private var isPushingThemeState = false
    private var queuedPayload: EncodedStatusPayload?
    private var queuedThemeState: String?
    private var crashTimestamps: [ContinuousClock.Instant] = []
    private var errorLabel: NSTextField?

    init(
        frame: NSRect,
        screen: DisplayGeometry,
        displays: DisplayTopology,
        preferences: ThemePreferences,
        package: AnimationPackage,
        hostVersion: String,
        resourceRules: Task<WKContentRuleList, any Error>,
        currentPayloadProvider: @escaping () -> EncodedStatusPayload,
        currentThemeStateProvider: @escaping () -> String?,
        onThemeStateUpdate: @escaping (ObjectIdentifier, String) -> Void,
        onInvalidate: @escaping (ObjectIdentifier) -> Void
    ) {
        self.screen = screen
        self.displays = displays
        self.preferences = preferences
        self.package = package
        self.hostVersion = hostVersion
        self.currentPayloadProvider = currentPayloadProvider
        self.currentThemeStateProvider = currentThemeStateProvider
        self.onThemeStateUpdate = onThemeStateUpdate
        self.onInvalidate = onInvalidate
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.isOpaque = true
        autoresizingMask = [.width, .height]
        loadTask = Task { [weak self] in
            do {
                let rules = try await resourceRules.value
                guard !Task.isCancelled else { return }
                self?.load(rules: rules)
            } catch {
                self?.showLoadError()
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    private func load(rules: WKContentRuleList) {
        guard case .preparing = state else { return }
        let initial = currentPayloadProvider()
        bridgeToken = UUID().uuidString

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.userContentController.add(rules)
        configuration.userContentController.add(
            WeakThemeStateHandler(owner: self),
            name: AnimationBridgeScript.themeStateMessageName
        )
        configuration.userContentController.addUserScript(makeBootstrapScript(initial: initial))
        configuration.setURLSchemeHandler(AnimationResources(package: package), forURLScheme: AnimationResources.scheme)

        let webView = WKWebView(frame: bounds, configuration: configuration)
        webView.autoresizingMask = [.width, .height]
        webView.underPageBackgroundColor = .black
        webView.isHidden = true
        webView.navigationDelegate = self
        addSubview(webView)
        self.webView = webView

        state = .loading(injectedRevision: initial.revision)
        webView.load(URLRequest(url: AnimationResources.entryURL))
    }

    private func makeBootstrapScript(initial: EncodedStatusPayload) -> WKUserScript {
        WKUserScript(
            source: AnimationBridgeScript.bootstrapSource(
                hostVersion: hostVersion,
                screen: screen,
                displays: displays,
                preferences: preferences,
                initialPayload: initial,
                bridgeToken: bridgeToken,
                initialThemeStateJSON: currentThemeStateProvider()
            ),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    }

    func receiveThemeStateMessage(token: String, json: String) {
        guard token == bridgeToken else { return }
        if case .tornDown = state { return }
        onThemeStateUpdate(ObjectIdentifier(self), json)
    }

    func enqueueThemeState(_ json: String) {
        switch state {
        case .preparing, .loading:
            queuedThemeState = json
        case .ready:
            queuedThemeState = json
            drainThemeStateQueueIfIdle()
        case .failed, .tornDown:
            break
        }
    }

    func enqueueStatus(_ payload: EncodedStatusPayload) {
        switch state {
        case .preparing, .loading:
            queuedPayload = payload
        case .ready(let delivered):
            guard payload.revision > delivered else { return }
            queuedPayload = payload
            drainQueueIfIdle()
        case .failed, .tornDown:
            break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true, action.request.url == AnimationResources.entryURL else {
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard case .loading(let injectedRevision) = state else { return }
        state = .ready(deliveredRevision: injectedRevision)
        errorLabel?.removeFromSuperview()
        errorLabel = nil
        webView.isHidden = false

        if let pending = queuedPayload, pending.revision > injectedRevision {
            drainQueueIfIdle()
        } else {
            queuedPayload = nil
        }
        if queuedThemeState != nil {
            drainThemeStateQueueIfIdle()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard case .tornDown = state else {
            state = .failed
            showLoadError()
            return
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        guard case .tornDown = state else {
            state = .failed
            webView.isHidden = true
            showLoadError()
            return
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if case .tornDown = state { return }

        let now = ContinuousClock.now
        crashTimestamps.removeAll { now - $0 > .seconds(60) }
        guard crashTimestamps.count < 3 else {
            state = .failed
            webView.isHidden = true
            showLoadError()
            return
        }
        crashTimestamps.append(now)

        pushTask?.cancel()
        pushTask = nil
        themeStatePushTask?.cancel()
        themeStatePushTask = nil
        isPushing = false
        isPushingThemeState = false
        webView.isHidden = true
        state = .preparing

        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, case .preparing = self.state, let webView = self.webView else { return }
            let fresh = self.currentPayloadProvider()
            self.bridgeToken = UUID().uuidString
            let ucc = webView.configuration.userContentController
            ucc.removeAllUserScripts()
            ucc.addUserScript(self.makeBootstrapScript(initial: fresh))
            self.state = .loading(injectedRevision: fresh.revision)
            webView.load(URLRequest(url: AnimationResources.entryURL))
        }
    }

    private func drainQueueIfIdle() {
        guard !isPushing, let webView, let payload = queuedPayload else { return }
        guard case .ready = state else { return }
        queuedPayload = nil
        isPushing = true

        let token = bridgeToken
        pushTask = Task { [weak self] in
            defer { self?.isPushing = false }
            do {
                _ = try await webView.callAsyncJavaScript(
                    AnimationBridgeScript.pushBody,
                    arguments: ["token": token, "json": payload.jsonString],
                    in: nil,
                    in: .page
                )
                guard let self, case .ready = self.state else { return }
                self.state = .ready(deliveredRevision: payload.revision)
                self.drainQueueIfIdle()
            } catch {
                // Keep view visible; next update will retry.
            }
        }
    }

    private func drainThemeStateQueueIfIdle() {
        guard !isPushingThemeState, let webView, let json = queuedThemeState else { return }
        guard case .ready = state else { return }
        queuedThemeState = nil
        isPushingThemeState = true

        let token = bridgeToken
        themeStatePushTask = Task { [weak self] in
            defer { self?.isPushingThemeState = false }
            do {
                _ = try await webView.callAsyncJavaScript(
                    AnimationBridgeScript.pushThemeStateBody,
                    arguments: ["token": token, "json": json],
                    in: nil,
                    in: .page
                )
                guard let self, case .ready = self.state else { return }
                self.drainThemeStateQueueIfIdle()
            } catch {
                // Ignore transient JS push errors; next state change will sync.
            }
        }
    }

    func invalidate() {
        if case .tornDown = state { return }
        state = .tornDown
        onInvalidate(ObjectIdentifier(self))
        loadTask?.cancel()
        pushTask?.cancel()
        themeStatePushTask?.cancel()
        recoveryTask?.cancel()
        loadTask = nil
        pushTask = nil
        themeStatePushTask = nil
        recoveryTask = nil
        queuedPayload = nil
        queuedThemeState = nil
        isPushing = false
        isPushingThemeState = false
        if let webView {
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: AnimationBridgeScript.themeStateMessageName
            )
            webView.configuration.userContentController.removeAllUserScripts()
            webView.configuration.userContentController.removeAllContentRuleLists()
            webView.removeFromSuperview()
            self.webView = nil
        }
    }

    private func showLoadError() {
        guard errorLabel == nil else { return }
        let label = NSTextField(labelWithString: "Failed to load animation")
        label.textColor = NSColor.white.withAlphaComponent(0.8)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        errorLabel = label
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
