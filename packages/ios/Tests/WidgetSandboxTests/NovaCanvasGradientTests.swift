import Foundation
import XCTest
import WidgetSandboxProtocol
@testable import WidgetSandbox

final class NovaCanvasGradientTests: QuickJSTestCase {
    private let formats: [Set<String>] = [[], ["canvasWords"], ["binaryOps"], ["binaryOps", "canvasWords"]]

    private func run(_ script: String, features: Set<String>, completion: String, file: StaticString = #filePath, line: UInt = #line) {
        let html = """
            <canvas id="c" width="80" height="60"></canvas><script>
            const ctx = document.getElementById('c').getContext('2d');
            function gradient(color) {
                const g = ctx.createLinearGradient(0, 0, 0, 60);
                g.addColorStop(0, color);
                g.addColorStop(1, color);
                return g;
            }
            \(script)
            </script>
            """
        let delegate = RecordingDelegate()
        var config = SandboxConfig(innerWidth: 80, innerHeight: 60, devicePixelRatio: 1, theme: "light")
        config.features = features
        let engine = SandboxEngine(html: html, config: config, backend: .nova)
        engine.delegate = delegate
        engine.start()
        defer { engine.terminate() }

        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let done = delegate.lock.withLock {
                delegate.died != nil || delegate.logs.contains { $0.0 == "error" || $0.1 == completion }
            }
            if done { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let (binaryBatches, wordPayloads) = engine.queue.sync { (engine.binaryBatches, engine.canvasWordPayloads) }
        let label = "features \(features.sorted())"
        #if DEBUG
        let collections = engine.queue.sync { engine.gradientPressureCollections }
        XCTAssertGreaterThan(collections, 0, label, file: file, line: line)
        #endif
        XCTAssertEqual(binaryBatches > 0, features.contains("binaryOps"), label, file: file, line: line)
        XCTAssertEqual(wordPayloads > 0, features.contains("canvasWords"), label, file: file, line: line)
        delegate.lock.withLock {
            XCTAssertNil(delegate.died, label, file: file, line: line)
            XCTAssertFalse(delegate.logs.contains { $0.0 == "error" }, "\(label): \(delegate.logs)", file: file, line: line)
            XCTAssertTrue(delegate.logs.contains { $0.1 == completion }, "\(label): \(delegate.logs)", file: file, line: line)
        }
    }

    func testNovaDropsAnUnreferencedObjectBetweenJobs() throws {
        try XCTSkipUnless(QuickJSBackend.isNovaAvailable)
        let js = QuickJSContext(memoryLimitBytes: 16 << 20, maxStackBytes: JSThread.jsStackLimit, backend: .nova)
        _ = try js.evaluate("globalThis.weakTest = new WeakRef({}); void 0", filename: "test.js")
        js.executePendingJobs { _ in }
        js.collectGarbage()
        let result = try js.evaluate("typeof weakTest.deref()", filename: "test.js")
        guard case let .string(value) = result else { return XCTFail("Missing weak-reference result") }
        XCTAssertEqual(value, "undefined")
    }

    func testGradientChurnAcrossTurnsPreservesLiveAndSavedPaints() throws {
        try XCTSkipUnless(QuickJSBackend.isNovaAvailable)
        for features in formats {
            run("""
                const held = gradient('yellow');
                ctx.fillStyle = gradient('red'); const red = ctx.fillStyle._id; ctx.save();
                ctx.fillStyle = gradient('blue'); const blue = ctx.fillStyle._id; ctx.save();
                let ticks = 0;
                function draw() {
                    ctx.clearRect(0, 0, 80, 60);
                    for (let i = 0; i < 128; i++) {
                        const fresh = gradient('lime');
                        if (fresh._id === red || fresh._id === blue || fresh._id === held._id) throw Error('live gradient ID reused');
                        ctx.fillStyle = fresh;
                        ctx.fillRect(0, 20, 80, 40);
                    }
                    if (++ticks < 80) { setTimeout(draw, 0); return; }
                    ctx.restore();
                    if (ctx.fillStyle._id !== blue) throw Error('blue paint lost');
                    ctx.fillRect(0, 0, 20, 20);
                    ctx.restore();
                    if (ctx.fillStyle._id !== red) throw Error('red paint lost');
                    ctx.fillRect(20, 0, 20, 20);
                    ctx.fillStyle = held;
                    ctx.fillRect(40, 0, 20, 20);
                    console.log('gradient-churn-complete');
                }
                setTimeout(draw, 0);
                """, features: features, completion: "gradient-churn-complete")
        }
    }

    func testGradientLimitStillRejectsThe4097thLiveGradient() throws {
        try XCTSkipUnless(QuickJSBackend.isNovaAvailable)
        for features in formats {
            run("""
                const held = [];
                function fill() {
                    for (let i = 0; i < 128; i++) held.push(ctx.createLinearGradient(0, 0, 0, 60));
                    if (held.length < 4096) { setTimeout(fill, 0); return; }
                    if (new Set(held.map(g => g._id)).size !== 4096) throw Error('live gradient ID reused');
                    try {
                        ctx.createLinearGradient(0, 0, 0, 60);
                    } catch (e) {
                        if (e instanceof RangeError && e.message === 'Too many live canvas gradients') {
                            console.log('live-gradient-limit-preserved');
                            return;
                        }
                        throw e;
                    }
                    throw Error('live gradient limit bypassed');
                }
                setTimeout(fill, 0);
                """, features: features, completion: "live-gradient-limit-preserved")
        }
    }

    func testOnlyGradientDefinitionsCountTowardPressure() {
        let canvas = #"{"op":"canvas","id":9,"cmds":[["g",1,"linear",0,0,0,60],["gs",1,0,"red"],["s","fillStyle",{"g":1}],["c","test",[["g",2,"linear"]]]]}"#
        let other = #"{"op":"text","id":3,"data":"[\"g\",3]","attrs":{"cmds":[["g",4,"linear"]]}}"#
        let json = "[\(other),\(canvas)]"
        let counts = json.withSpan { CanvasBatchFastPath.commandCounts(inJSON: $0, countGradients: true) }
        XCTAssertEqual(counts.gradients, 1)
        XCTAssertEqual(counts.commands, SandboxEngine.countCanvasCommands(inJSON: json))

        var encoder = BinaryOpsEncoder()
        encoder.begin(reset: true)
        encoder.element(5, tag: "div", svg: false, attributes: [("class", "🎉")])
        encoder.text(6, "🎉 " + canvas)
        encoder.insert(parent: 5, 6, before: 0)
        encoder.style(9, "font-family", "é", important: true)
        encoder.attribute(9, "title", "🎉")
        encoder.removeAttribute(9, "title")
        encoder.text(7, "comment", code: .comment)
        encoder.text(6, "data", code: .data)
        encoder.remove(7)
        encoder.canvas(8, key: 0)
        encoder.json(other)
        encoder.json(canvas)
        let payload = encoder.finish()
        XCTAssertEqual(BinaryOps.inlineCanvasGradients(words: payload.words.span, bytes: payload.strings.span), 1)
        XCTAssertEqual(BinaryOps.inlineCanvasGradients(words: payload.words.span, bytes: Array(payload.strings.dropLast()).span), 0)

        let words = WidgetCanvasBatch(words: [3, 0, 1, 0, 4, -1, 1, 0, 1, 1, 0, 1, 2, 1], strings: ["linear", "fillStyle"])
        XCTAssertEqual(CanvasWords.commandCounts(words, countGradients: true)?.gradients, 1)
        let truncated = WidgetCanvasBatch(words: Array(words.words.dropLast()), strings: words.strings)
        XCTAssertNil(CanvasWords.commandCounts(truncated, countGradients: true))
    }
}
