import XCTest
import WidgetSandboxProtocol
@testable import WidgetSandbox

/// A client-mode engine whose remote side is the test: every privileged call is forged, so only the host's own
/// gates (taps it delivered, visibility, the message's flags) decide.
final class RemoteEngineTests: QuickJSTestCase {
    private final class Channel: SandboxRemoteChannel {
        var sink: any SandboxRemoteSink?
        var calls: [String] = []
        var answers: [(Int, SandboxRemoteOutcome)] = []
        var closed = false
        func attach(_ sink: any SandboxRemoteSink) { self.sink = sink }
        func prewarm(features: Set<String>) { calls.append("prewarm") }
        func start(html: String, config: SandboxConfig) { calls.append("start") }
        func event(_ json: String) { calls.append("event") }
        func activationEvent(_ json: String, gesture: Int) { calls.append("activation:\(gesture)") }
        func frame(_ time: Double) { calls.append("frame") }
        func viewport(innerWidth: Double, innerHeight: Double, dpr: Double) { calls.append("viewport") }
        func resize(_ entriesJson: String) { calls.append("resize") }
        func theme(_ theme: String, params: [String: String]) { calls.append("theme") }
        func contentSafeArea(_ area: WidgetContentSafeArea) { calls.append("safeArea") }
        func setData(_ data: WidgetData) { calls.append("data") }
        func setVisible(_ visible: Bool) { calls.append("visible:\(visible)") }
        func pressBegan() { calls.append("press") }
        func pressEnded() { calls.append("release") }
        func stop(reason: String) { calls.append("stop:\(reason)") }
        func answer(request id: Int, outcome: SandboxRemoteOutcome) { answers.append((id, outcome)) }
        func morph(html: String, completion: @escaping (Bool) -> Void) { completion(true) }
        func evaluateTrusted(_ code: String, completion: @escaping (String?) -> Void) { completion("{\"ok\":true}") }
        func collectGarbage() {}
        func close() { closed = true }
    }

    private final class Delegate: SandboxEngineDelegate {
        var actions: [WidgetAction] = []
        var copies: [String] = []
        var requests: [(WidgetRequest, WidgetRequestCompletion)] = []
        var walletCalls: [(WalletCall, WidgetRequestCompletion)] = []
        var commits: [SdkPolicy.StorageCommit] = []
        var diags: [String] = []
        var died: [String] = []
        var order: [String] = []
        var anchors: [WidgetResizeAnchor] = []
        var watches: [Bool] = []
        func engine(_ engine: SandboxEngine, ops json: String) { order.append("ops") }
        func engine(_ engine: SandboxEngine, query json: String) -> (json: String, binary: Data?) { order.append("query"); return ("{}", nil) }
        func engine(_ engine: SandboxEngine, listen json: String) {}
        func engine(_ engine: SandboxEngine, preventDefault json: String) {}
        func engineRequestsFrame(_ engine: SandboxEngine) { order.append("frame") }
        func engine(_ engine: SandboxEngine, log level: String, text: String) { order.append("log:\(level):\(text.count)") }
        func engine(_ engine: SandboxEngine, diag kind: String, detail: String) { diags.append(kind) }
        func engine(_ engine: SandboxEngine, bridge method: String, argsJson: String) {}
        func engine(_ engine: SandboxEngine, action: WidgetAction) { actions.append(action) }
        func engine(_ engine: SandboxEngine, copyText: String) { copies.append(copyText) }
        func engine(_ engine: SandboxEngine, request: WidgetRequest, respond: WidgetRequestCompletion) { requests.append((request, respond)) }
        func engine(_ engine: SandboxEngine, wallet: WalletCall, respond: WidgetRequestCompletion) { walletCalls.append((wallet, respond)) }
        func engine(_ engine: SandboxEngine, storageCommit: SdkPolicy.StorageCommit) { commits.append(storageCommit) }
        func engine(_ engine: SandboxEngine, resizeAnchor: WidgetResizeAnchor) { anchors.append(resizeAnchor) }
        func engine(_ engine: SandboxEngine, watchesPublicData: Bool) { watches.append(watchesPublicData) }
        func engineLoaded(_ engine: SandboxEngine) {}
        func engine(_ engine: SandboxEngine, stats: SandboxStats) {}
        func engine(_ engine: SandboxEngine, died reason: String) { died.append(reason) }
    }

    private var _channel: Channel?
    private var channel: Channel { get throws { try XCTUnwrap(_channel) } }
    private var _engine: SandboxEngine?
    private var engine: SandboxEngine { get throws { try XCTUnwrap(_engine) } }
    private var _recorder: Delegate?
    private var delegate: Delegate { get throws { try XCTUnwrap(_recorder) } }
    private func make(context: WidgetContext = WidgetContext(canQuery: true), policy: SandboxPolicy = .strict) throws {
        _channel = Channel()
        _engine = SandboxEngine(remote: try channel, features: [])
        _recorder = Delegate()
        try engine.delegate = try delegate
        var config = SandboxConfig(innerWidth: 300, innerHeight: 200, devicePixelRatio: 2, theme: "light")
        config.context = context
        config.policy = policy
        try engine.start(html: "<p>x</p>", config: config)
        try settle()
    }

    private func settle() throws {
        _ = try engine.queue.sync { true }
    }

    private var sink: any SandboxRemoteSink { get throws { try XCTUnwrap(channel.sink) } }

    private func tap(_ gesture: Int) throws {
        try engine.activationEvent(json: "{\"type\":\"click\"}", gesture: gesture)
        try settle()
    }

    func testInputsGoToTheChannelInOrder() throws {
        try make()
        try engine.event(json: "{}")
        try engine.frame(time: 1)
        try engine.viewport(innerWidth: 1, innerHeight: 2, dpr: 2)
        try engine.theme("dark")
        try engine.setVisible(false)
        try engine.setVisible(true)
        try engine.pressBegan()
        try engine.pressEnded()
        try settle()
        XCTAssertEqual(try channel.calls, ["start", "event", "frame", "viewport", "theme", "visible:false", "visible:true", "press", "release"])
    }

    func testForgedLinkWithoutATapIsRefused() throws {
        try make()
        try sink.remoteBridge(method: "openLink", argsJson: "[\"https://example.com/\"]")
        try settle()
        XCTAssertTrue(try delegate.actions.isEmpty)
        XCTAssertEqual(try delegate.diags, ["activation-blocked"])
    }

    func testOneTapAllowsOnePrivilegedCall() throws {
        try make()
        try tap(1)
        try sink.remoteBridge(method: "openLink", argsJson: "[\"https://example.com/\"]")
        try sink.remoteBridge(method: "openLink", argsJson: "[\"https://example.com/again\"]")
        try sink.remoteCopyText("secret")
        try settle()
        XCTAssertEqual(try delegate.actions, [.openLink(try XCTUnwrap(URL(string: "https://example.com/")))])
        XCTAssertTrue(try delegate.copies.isEmpty)
        try tap(2)
        try sink.remoteCopyText("ok")
        try settle()
        XCTAssertEqual(try delegate.copies, ["ok"])
    }

    func testEachTapAllowsOneCallEvenWhenTheCallsArriveLater() throws {
        try make()
        try tap(1)
        try tap(2)
        try tap(2)
        try sink.remoteBridge(method: "openLink", argsJson: "[\"https://example.com/1\"]")
        try sink.remoteBridge(method: "openLink", argsJson: "[\"https://example.com/2\"]")
        try sink.remoteBridge(method: "openLink", argsJson: "[\"https://example.com/3\"]")
        try settle()
        XCTAssertEqual(try delegate.actions, [.openLink(try XCTUnwrap(URL(string: "https://example.com/1"))), .openLink(try XCTUnwrap(URL(string: "https://example.com/2")))])
        try tap(1)
        try sink.remoteBridge(method: "openLink", argsJson: "[\"https://example.com/old\"]")
        try settle()
        XCTAssertEqual(try delegate.actions.count, 2, "a gesture older than a spent one grants nothing")
    }

    func testDeathInsideATaskStillEndsTheTask() throws {
        try make()
        final class Tasks: SandboxEngineDelegate {
            var events: [String] = []
            func engineTaskStarted(_ engine: SandboxEngine) { events.append("begin") }
            func engineTaskCompleted(_ engine: SandboxEngine) { events.append("end") }
            func engine(_ engine: SandboxEngine, ops json: String) { events.append("ops") }
            func engine(_ engine: SandboxEngine, query json: String) -> (json: String, binary: Data?) { ("{}", nil) }
            func engine(_ engine: SandboxEngine, listen json: String) {}
            func engine(_ engine: SandboxEngine, preventDefault json: String) {}
            func engineRequestsFrame(_ engine: SandboxEngine) {}
            func engine(_ engine: SandboxEngine, log level: String, text: String) {}
            func engine(_ engine: SandboxEngine, diag kind: String, detail: String) {}
            func engine(_ engine: SandboxEngine, bridge method: String, argsJson: String) {}
            func engineLoaded(_ engine: SandboxEngine) {}
            func engine(_ engine: SandboxEngine, stats: SandboxStats) {}
            func engine(_ engine: SandboxEngine, died reason: String) { events.append("died") }
        }
        let tasks = Tasks()
        try engine.delegate = tasks
        try sink.remoteTaskStarted()
        try sink.remoteOps("[]", canvas: [:])
        try sink.remoteDied("CPU")
        try sink.remoteTaskCompleted()
        try sink.remoteTaskStarted()
        try settle()
        XCTAssertEqual(tasks.events, ["begin", "ops", "died", "end"])
        try make()
        try engine.delegate = tasks
        tasks.events = []
        try sink.remoteTaskStarted()
        try sink.remoteDisconnected()
        try settle()
        XCTAssertEqual(tasks.events, ["begin", "died", "end"])
    }

    func testTapOnHiddenWidgetGrantsNothing() throws {
        try make()
        try engine.setVisible(false)
        try tap(1)
        try engine.setVisible(true)
        try sink.remoteBridge(method: "openTelegramLink", argsJson: "[\"https://t.me/durov\"]")
        try settle()
        XCTAssertTrue(try delegate.actions.isEmpty)
    }

    func testGrantExpires() throws {
        try make()
        try tap(1)
        Thread.sleep(forTimeInterval: SandboxEngine.remoteGrantWindowMs / 1000 + 0.1)
        try sink.remoteCopyText("late")
        try settle()
        XCTAssertTrue(try delegate.copies.isEmpty)
    }

    func testMalformedBridgeCallsAreRejected() throws {
        try make()
        try tap(1)
        try sink.remoteBridge(method: "openLink", argsJson: "[\"javascript:alert(1)\"]")
        try sink.remoteBridge(method: "openLink", argsJson: "not json")
        try sink.remoteBridge(method: "exec", argsJson: "[]")
        try sink.remoteBridge(method: "copyText", argsJson: "[\"x\"]")
        try sink.remoteBridge(method: "request", argsJson: "[1,\"x\"]")
        try settle()
        XCTAssertTrue(try delegate.actions.isEmpty)
        XCTAssertTrue(try delegate.copies.isEmpty)
        XCTAssertTrue(try delegate.requests.isEmpty)
        XCTAssertEqual(try delegate.diags.filter { $0 == "bridge-rejected" }.count, 5)
    }

    func testRequestWithoutCanQueryIsRefusedAndSettles() throws {
        try make(context: WidgetContext(canQuery: false))
        try tap(1)
        try sink.remoteRequest(id: 7, data: "x", wallet: false)
        try settle()
        XCTAssertTrue(try delegate.requests.isEmpty)
        XCTAssertEqual(try channel.answers.first?.0, 7)
        XCTAssertEqual(try channel.answers.first?.1, .failure(.notAllowed))
    }

    func testForegroundRequestNeedsATapAndOneInFlight() throws {
        try make()
        try sink.remoteRequest(id: 1, data: "no tap", wallet: false)
        try settle()
        XCTAssertTrue(try delegate.requests.isEmpty)
        XCTAssertEqual(try channel.answers.last?.1, .failure(.rateLimited))
        try tap(1)
        try sink.remoteRequest(id: 2, data: "tapped", wallet: false)
        try sink.remoteRequest(id: 3, data: "second", wallet: false)
        try settle()
        XCTAssertEqual(try delegate.requests.map { $0.0.data }, ["tapped"])
        XCTAssertEqual(try channel.answers.last?.0, 3)
        try delegate.requests[0].1(.success(WidgetRequestAnswer(result: "done")))
        try settle()
        XCTAssertEqual(try channel.answers.last?.0, 2)
        XCTAssertEqual(try channel.answers.last?.1, .answer("done"))
    }

    func testBackgroundRequestsNeedTheFlagAndAreRateLimited() throws {
        try make(context: WidgetContext(canQuery: true, backgroundQuery: true))
        try sink.remoteRequest(id: 1, data: "a", wallet: false)
        try settle()
        XCTAssertEqual(try delegate.requests.count, 1)
        try delegate.requests[0].1(.success(WidgetRequestAnswer()))
        try settle()
        try sink.remoteRequest(id: 2, data: "b", wallet: false)
        try settle()
        XCTAssertEqual(try delegate.requests.count, 1)
        XCTAssertEqual(try channel.answers.last?.1, .failure(.rateLimited))
        try engine.setVisible(false)
        try engine.setVisible(true)
        try settle()
        try sink.remoteRequest(id: 3, data: "c", wallet: false)
        try settle()
        XCTAssertEqual(try delegate.requests.count, 2)
        try engine.setVisible(false)
        try settle()
        try delegate.requests[1].1(.failure(.timeout))
        try sink.remoteRequest(id: 4, data: "hidden", wallet: false)
        try settle()
        XCTAssertEqual(try delegate.requests.count, 2)
    }

    func testWalletRequestAndFollowUpUseHostPermissionAndGrant() throws {
        try make(context: WidgetContext(canQuery: true, backgroundQuery: true, wallet: true))
        let call = WalletCall.signData(SignDataPayload(type: .text, text: "Sign me"), data: "data")
        let payload = SandboxRemoteCoding.encode(wallet: call)
        try sink.remoteRequest(id: 1, data: "wallet", wallet: true)
        try sink.remoteWallet(id: 2, payload: payload)
        try settle()
        XCTAssertTrue(try delegate.requests.isEmpty)
        XCTAssertTrue(try delegate.walletCalls.isEmpty)
        XCTAssertEqual(try channel.answers.map { $0.1 }, [.failure(.notAllowed), .failure(.notAllowed)])

        try tap(1)
        try sink.remoteRequest(id: 3, data: "wallet", wallet: true)
        try settle()
        XCTAssertEqual(try delegate.requests.first?.0, WidgetRequest(data: "wallet", wallet: true))
        try delegate.requests.first?.1(.success(WidgetRequestAnswer(result: "grant")))
        try settle()

        try sink.remoteWallet(id: 4, payload: Data("[1,\"signData\",{},\"data\"]".utf8))
        try sink.remoteWallet(id: 5, payload: payload)
        try settle()
        XCTAssertEqual(try delegate.walletCalls.first?.0, call)
        try delegate.walletCalls.first?.1(.failure(.rejected))
        try settle()
        XCTAssertEqual(try channel.answers.last?.1, .failure(.rejected))

        try sink.remoteWallet(id: 6, payload: payload)
        try settle()
        XCTAssertEqual(try delegate.walletCalls.count, 1)
        XCTAssertEqual(try channel.answers.last?.1, .failure(.notAllowed))
    }

    func testPreviewTakesNoActionsOrStorage() throws {
        try make(context: WidgetContext(canQuery: true, preview: true))
        try tap(1)
        try sink.remoteBridge(method: "openLink", argsJson: "[\"https://example.com/\"]")
        try sink.remoteStorage("{\"local\":{\"a\":\"b\"}}")
        try sink.remoteWatchesPublicData(true)
        try sink.remoteRequest(id: 1, data: "x", wallet: false)
        try sink.remoteResizeAnchor("bottom")
        try settle()
        XCTAssertTrue(try delegate.actions.isEmpty)
        XCTAssertTrue(try delegate.commits.isEmpty)
        XCTAssertTrue(try delegate.watches.isEmpty)
        XCTAssertTrue(try delegate.requests.isEmpty)
        XCTAssertEqual(try delegate.anchors, [.bottom])
    }

    func testStorageIsCheckedAgain() throws {
        try make()
        try sink.remoteStorage("{\"local\":{\"a\":\"b\"}}")
        try sink.remoteStorage("{\"local\":{\"a\":\"" + String(repeating: "x", count: 10_000) + "\"}}")
        try sink.remoteStorage("[1,2]")
        try settle()
        XCTAssertEqual(try delegate.commits, [SdkPolicy.StorageCommit(local: ["a": "b"], session: nil)])
        XCTAssertEqual(try delegate.diags.filter { $0 == "storage-rejected" }.count, 2)
    }

    func testHapticsPassTheHostGate() throws {
        try make()
        for _ in 0 ..< 40 { try sink.remoteBridge(method: "haptic", argsJson: "[\"selection\"]") }
        try settle()
        XCTAssertLessThan(try delegate.actions.count, 40)
        XCTAssertGreaterThan(try delegate.actions.count, 0)
    }

    func testOrderIsKeptAcrossQueriesAndTextIsBounded() throws {
        try make()
        try sink.remoteOps("[]", canvas: [:])
        let answer = try sink.remoteQuery("{\"q\":\"rect\"}")
        try sink.remoteLog(level: "weird", text: String(repeating: "y", count: 100_000))
        try sink.remoteRequestsFrame()
        try settle()
        XCTAssertEqual(answer.json, "{}")
        XCTAssertEqual(try delegate.order, ["ops", "query", "log:log:\(SandboxEngine.remoteTextLimit)", "frame"])
    }

    func testHiddenWidgetGetsNoFrameRequests() throws {
        try make()
        try engine.setVisible(false)
        try sink.remoteRequestsFrame()
        try settle()
        XCTAssertFalse(try delegate.order.contains("frame"))
    }

    func testDisconnectKillsOnceAndSilencesTheRest() throws {
        try make()
        try sink.remoteDisconnected()
        try sink.remoteDied("again")
        try sink.remoteOps("[]", canvas: [:])
        try tap(1)
        try sink.remoteCopyText("x")
        try settle()
        XCTAssertEqual(try delegate.died, ["the widget engine process ended"])
        XCTAssertTrue(try delegate.order.isEmpty)
        XCTAssertTrue(try delegate.copies.isEmpty)
        XCTAssertTrue(try channel.closed)
    }

    func testADeathBeforeTheDelegateReachesItLater() throws {
        _channel = Channel()
        _engine = SandboxEngine(remote: try channel, features: [])
        try XCTUnwrap(channel.sink).remoteDied("refused at open")
        try settle()
        _recorder = Delegate()
        try engine.delegate = try delegate
        try settle()
        XCTAssertEqual(try delegate.died, ["refused at open"])
        XCTAssertTrue(try channel.closed)
    }

    func testTerminateTellsTheEngineAndCloses() throws {
        try make()
        try engine.terminate()
        try settle()
        XCTAssertEqual(try delegate.died, ["terminated"])
        XCTAssertTrue(try channel.calls.contains("stop:terminated"))
        XCTAssertTrue(try channel.closed)
    }

    func testConfigRoundTrip() {
        var config = SandboxConfig(innerWidth: 320, innerHeight: 240, devicePixelRatio: 2, theme: "dark")
        config.features = ["binaryOps", "canvasWords"]
        config.policy = .compat
        config.themeParams = ["bg_color": "#000000"]
        config.locale = "ru-RU"
        config.contentSafeArea = WidgetContentSafeArea(top: 1, right: 2, bottom: 3, left: 4, cornerLeft: 5, cornerRight: 6)
        config.storage = WidgetStorage(local: ["a": "b"], session: ["c": "d"])
        config.data = WidgetData(chatData: "chat", publicData: "public")
        config.context = WidgetContext(isCopy: true, canQuery: true, backgroundQuery: true, chatType: .group, viewer: WidgetViewer(id: 42, firstName: "Ann", username: "ann", isPremium: true), preview: false, wallet: true)
        config.maxTimers = 12
        config.visible = false
        let decoded = Self.roundTrip(config)
        XCTAssertEqual(decoded?.features, config.features)
        XCTAssertEqual(decoded?.policy, .compat)
        XCTAssertEqual(decoded?.themeParams, config.themeParams)
        XCTAssertEqual(decoded?.locale, "ru-RU")
        XCTAssertEqual(decoded?.contentSafeArea, config.contentSafeArea)
        XCTAssertEqual(decoded?.storage, config.storage)
        XCTAssertEqual(decoded?.data, config.data)
        XCTAssertEqual(decoded?.context, config.context)
        XCTAssertEqual(decoded?.maxTimers, 12)
        XCTAssertEqual(decoded?.visible, false)
        XCTAssertEqual(decoded?.theme, "dark")
    }

    func testProfileSurfaceSurvivesRemoteConfiguration() {
        var config = SandboxConfig(innerWidth: 320, innerHeight: 240, devicePixelRatio: 2, theme: "dark")
        config.context = WidgetContext(canQuery: true, surface: .profile)

        let decoded = Self.roundTrip(config)
        XCTAssertEqual(decoded?.context, config.context)
    }

    private static func roundTrip(_ config: SandboxConfig) -> SandboxConfig? {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: SandboxConfigWire(config), requiringSecureCoding: true) else { return nil }
        return (try? NSKeyedUnarchiver.unarchivedObject(ofClass: SandboxConfigWire.self, from: data))?.config
    }

    func testConfigWireRefusesOutOfRangeValues() throws {
        var config = SandboxConfig(innerWidth: 320, innerHeight: 240, devicePixelRatio: 2, theme: "dark")
        config.maxTimers = 5000
        XCTAssertNil(Self.roundTrip(config))
        config.maxTimers = 12
        config.contentSafeArea = WidgetContentSafeArea(top: .nan, right: 0, bottom: 0, left: 0, cornerLeft: 0, cornerRight: 0)
        XCTAssertNil(Self.roundTrip(config))
        config.contentSafeArea = WidgetContentSafeArea()
        config.theme = String(repeating: "x", count: 65)
        XCTAssertNil(Self.roundTrip(config))
        XCTAssertNil(SandboxRemoteCoding.safeArea([1, 2, 3]))
        XCTAssertNil(SandboxRemoteCoding.outcome(answered: true, result: "x", failure: "timeout"))
        XCTAssertNil(SandboxRemoteCoding.outcome(answered: false, result: "x", failure: nil))
    }

    func testOutcomeAndStatsRoundTrip() {
        for outcome: SandboxRemoteOutcome in [.answer("x"), .answer(nil), .failure(.timeout), .failure(.rateLimited), .failure(.failed), .failure(.notAllowed), .failure(.rejected), .failure(.badRequest), .unsupported] {
            let wire = SandboxRemoteCoding.wire(outcome: outcome)
            XCTAssertEqual(SandboxRemoteCoding.outcome(answered: wire.answered, result: wire.result, failure: wire.failure), outcome)
        }
        var stats = SandboxStats()
        stats.jsMs = 12.5; stats.tasks = 3; stats.queries = 9; stats.queryMs = 1.25
        let decoded = SandboxRemoteCoding.decodeStats(SandboxRemoteCoding.encode(stats: stats))
        XCTAssertEqual(decoded?.tasks, 3)
        XCTAssertEqual(decoded?.queryMs, 1.25)
        XCTAssertEqual(SandboxRemoteCoding.decodeStats([.nan, -1, 1e300, 0, 0, .infinity, 0, 0, 0, 0])?.jsMs, 0)
        XCTAssertNil(SandboxRemoteCoding.decodeStats([1, 2]))
    }

    func testCanvasCodingRoundTripsAndSurvivesDamage() {
        let canvas = [3: WidgetCanvasBatch(words: [0, 1, -1, 2, 1, 5, 0, 7], strings: ["fillRect", "Привет"]), -2: WidgetCanvasBatch(words: [], strings: [])]
        let data = SandboxRemoteCoding.encode(canvas: canvas)
        let decoded = SandboxRemoteCoding.decodeCanvas(data)
        XCTAssertEqual(decoded?[3]?.words, canvas[3]?.words)
        XCTAssertEqual(decoded?[3]?.strings, canvas[3]?.strings)
        XCTAssertEqual(decoded?[-2]?.words.count, 0)
        for length in 0 ..< data.count {
            XCTAssertNil(SandboxRemoteCoding.decodeCanvas(data.prefix(length)))
        }
        var generator = SystemRandomNumberGenerator()
        for _ in 0 ..< 5000 {
            var damaged = [UInt8](data)
            for _ in 0 ..< Int.random(in: 1 ... 3, using: &generator) {
                damaged[Int.random(in: 0 ..< damaged.count, using: &generator)] = UInt8.random(in: 0 ... 255, using: &generator)
            }
            _ = SandboxRemoteCoding.decodeCanvas(Data(damaged))
        }
        var huge = Data()
        var count = UInt32(1).littleEndian
        withUnsafeBytes(of: &count) { huge.append(contentsOf: $0) }
        huge.append(Data(count: 8))
        var words = UInt32.max.littleEndian
        withUnsafeBytes(of: &words) { huge.append(contentsOf: $0) }
        XCTAssertNil(SandboxRemoteCoding.decodeCanvas(huge))
    }

    func testBinaryPayloadCodingIsBounded() {
        let payload = BinaryOpsPayload(words: [BinaryOps.magic, 1, -5], strings: [104, 105])
        let encoded = SandboxRemoteCoding.encode(binary: payload)
        let decoded = SandboxRemoteCoding.decodeBinary(words: encoded.words, strings: encoded.strings)
        XCTAssertEqual(decoded?.words, payload.words)
        XCTAssertEqual(decoded?.strings, payload.strings)
        XCTAssertNil(SandboxRemoteCoding.decodeBinary(words: Data([1, 2, 3]), strings: Data()))
    }

    func testLoopbackRunsAWidgetThroughTheHost() throws {
        let previous = SandboxEngine.remoteChannelFactory
        SandboxEngine.remoteChannelFactory = { SandboxLoopbackChannel(features: $0, backend: $1) }
        defer { SandboxEngine.remoteChannelFactory = previous }
        let renderer = LoopbackProbe()
        var options = WidgetHost.Options()
        options.features = ["binaryOps", "canvasWords", "webAnimations", "morphUpdates"]
        let host = try WidgetHost(html: "<div id='d'>a</div><script>var d=document.getElementById('d');d.style.height='50px';d.textContent='h:'+d.offsetHeight;</script>", options: options, rendererFactory: { _, _, _ in renderer })
        defer { host.destroy() }
        let deadline = Date().addingTimeInterval(5)
        while !(host.diagnostics.loaded && host.diagnostics.rendered) && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        XCTAssertTrue(host.diagnostics.loaded)
        XCTAssertNil(host.diagnostics.dead)
        XCTAssertTrue(renderer.log.contains("h:20"), renderer.log)
    }

    private final class LoopbackProbe: Renderer {
        let view = MainActor.assumeIsolated { PlatformView(frame: CGRect(x: 0, y: 0, width: 300, height: 100)) }  // XCTest runs these on the main thread
        var onMessage: ((String) -> Void)?
        var onDiag: ((String, String) -> Void)?
        var log = ""
        func load() { onMessage?("{\"type\":\"ready\"}") }
        func send(_ json: String) {
            log += json
            guard let message = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], message["type"] as? String == "query", let id = message["qid"] as? Int else { return }
            onMessage?("{\"type\":\"result\",\"qid\":\(id),\"result\":{\"x\":0,\"y\":0,\"width\":100,\"height\":20,\"offsetHeight\":20}}")
        }
        func setTheme(_ theme: String) {}
        func evaluate(_ script: String, completion: @escaping (String?) -> Void) { completion(nil) }
        func destroy() {}
    }
}
