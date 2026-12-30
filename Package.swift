// swift-tools-version:6.2
import PackageDescription

// The macOS integration branch runs widgets, our bundles and the trusted validator on Nova (packages/nova-engine). The
// WidgetSandbox library, the one an app links, has no JavaScript engine in it: Nova is in WidgetSandboxNova, which
// registers it at run time (`registerNovaEngine()`, `QuickJSBackend.useNovaEverywhere()`), so an app can link
// WidgetSandbox and run every widget and validator in a process of its own. QuickJS is not in WidgetSandbox either: CQuickJS (quickjs-ng) and CQuickJSBox (the same
// engine in a wasm2c box) are reached only through WidgetSandboxQuickJS, which plugs the native and the boxed engine
// into WidgetSandbox at run time (QuickJSBackend's engine registry) together with their `.qbc` bytecode, when its
// `registerQuickJSEngines()` is called. It exists for comparison: the tests (the Nova differential, the QuickJS suites)
// and tools link it and make that call, Telegram for macOS does neither. Without it `.native` and `.boxed` fail closed,
// as `.boxed` does where the box is not built.
let localCheckout = !#filePath.contains("/checkouts/")
let optimizedC: [CSetting] = localCheckout ? [.unsafeFlags(["-O3"])] : []
let optimizesDebug = localCheckout && Context.environment["WIDGET_SANDBOX_DEBUG_UNOPTIMIZED"] == nil

let package = Package(
    name: "WidgetSandbox",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [
        .library(name: "WidgetSandbox", targets: ["WidgetSandbox"]),
        .library(name: "WidgetSandboxProtocol", targets: ["WidgetSandboxProtocol"]),
        .library(name: "WidgetSandboxNova", targets: ["WidgetSandboxNova"]),
        .library(name: "WidgetSandboxResources", targets: ["WidgetSandboxResources"]),
        .library(name: "WidgetSandboxQuickJS", targets: ["WidgetSandboxQuickJS"]),
        .library(name: "CQuickJS", targets: ["CQuickJS"]),
        .library(name: "CQuickJSBox", targets: ["CQuickJSBox"]),
    ],
    targets: [
        // QuickJS from the TelegramMessenger/quickjs fork (quickjs-ng 0.17 with fixes; a git
        // submodule, MIT) + a tiny shim for Swift. The same sources build the Android library,
        // the desktop core and qjsc; the web/Node wasm is built from it in packages/quickjs-wasm.
        .target(
            name: "CQuickJS",
            path: "packages/ios/Sources/CQuickJS",
            exclude: [
                "quickjs/LICENSE", "quickjs/docs", "quickjs/examples", "quickjs/tests", "quickjs/test262", "quickjs/gen",
                "quickjs/CMakeLists.txt", "quickjs/Makefile", "quickjs/README.md", "quickjs/SECURITY.md", "quickjs/meson.build",
                "quickjs/meson_options.txt", "quickjs/amalgam.js", "quickjs/api-test.c", "quickjs/ctest.c", "quickjs/cxxtest.cc",
                "quickjs/fuzz.c", "quickjs/gc-stress-skip.txt", "quickjs/lre-test.c", "quickjs/qjs-wasi-reactor.c", "quickjs/qjs.c",
                "quickjs/qjs.man", "quickjs/qjsc.c", "quickjs/qjsc.man", "quickjs/quickjs-libc.c", "quickjs/repl.js",
                "quickjs/run-test262.c", "quickjs/standalone.js", "quickjs/test262-fast.conf", "quickjs/test262.conf",
                "quickjs/test262_errors.txt", "quickjs/tests.conf", "quickjs/unicode_download.sh", "quickjs/unicode_gen.c",
                "quickjs/unicode_gen_def.h", "quickjs/update-version.sh", "quickjs/builtin-array-fromasync.js",
                "quickjs/builtin-iterator-zip.js", "quickjs/builtin-iterator-zip-keyed.js",
            ],
            sources: ["quickjs/quickjs.c", "quickjs/dtoa.c", "quickjs/libregexp.c", "quickjs/libunicode.c", "shim/qjs_shim.c"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .headerSearchPath("quickjs"),
                .define("_GNU_SOURCE"),
                .define("QUICKJS_NG_BUILD"),
                .define("QJS_DISABLE_DUMPS"),
            ] + optimizedC
        ),
        // The same QuickJS commit inside a wasm2c box: compiled to wasm and translated back to C by
        // packages/quickjs-box/build.sh (generated/, committed), with WABT's runtime (wabt/) and a C host
        // layer over opaque handles (src/, include/). Only src/ is compiled: its files include the
        // generated code and the runtime after qjsbox_config.h. Opt-in (QuickJSBackend.boxed), macOS only
        // for now; it must be compiled optimized (an unoptimized box refuses to start).
        .target(
            name: "CQuickJSBox",
            path: "packages/quickjs-box",
            exclude: ["build.sh", "CLIENTS.md", "manifest.sha256", "guest", "wasm", "generated", "wabt", "tools"],
            sources: ["src"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("generated"),
                .headerSearchPath("wabt"),
            ] + optimizedC
        ),
        // Typed host -> renderer ops for in-process native renderers; no dependencies.
        .target(
            name: "WidgetSandboxProtocol",
            path: "packages/ios/Sources/WidgetSandboxProtocol"
        ),
        // Nova, a JavaScript engine in Rust without `unsafe`, as a static library behind a small C interface, macOS
        // only. Its xcframework is built, not committed (packages/nova-engine/README.md: Telegram for macOS builds it
        // from its nova submodule, anyone else with nova-safe's build script); until it is there, SwiftPM names the
        // missing file.
        .binaryTarget(name: "NovaEngineFFI", path: "packages/nova-engine/NovaEngineFFI.xcframework"),
        .target(
            name: "WidgetSandbox",
            dependencies: ["WidgetSandboxProtocol"],
            path: "packages/ios/Sources/WidgetSandbox"
        ),
        .target(
            name: "WidgetSandboxResources",
            path: "packages/ios/Sources/WidgetSandboxResources",
            resources: [.copy("WidgetJS")]
        ),
        // Nova behind WidgetSandbox's engine interface; registers only when `registerNovaEngine()` is called.
        .target(
            name: "WidgetSandboxNova",
            dependencies: [
                "WidgetSandbox", "WidgetSandboxResources",
                .target(name: "NovaEngineFFI", condition: .when(platforms: [.macOS])),
            ],
            path: "packages/ios/Sources/WidgetSandboxNova"
        ),
        // The native and the boxed QuickJS engines behind WidgetSandbox's engine interface, with the bundles' bytecode
        // (packages/core/scripts/build-native-bundles.ts writes it here).
        .target(
            name: "WidgetSandboxQuickJS",
            dependencies: [
                "WidgetSandbox", "WidgetSandboxResources", "CQuickJS",
                .target(name: "CQuickJSBox", condition: .when(platforms: [.macOS])),
            ],
            path: "packages/ios/Sources/WidgetSandboxQuickJS",
            resources: [.copy("WidgetJS")]
        ),
        .testTarget(
            name: "WidgetSandboxTests",
            dependencies: ["WidgetSandbox", "WidgetSandboxNova", "WidgetSandboxQuickJS"],
            path: "packages/ios/Tests/WidgetSandboxTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)

// Swift 6 with strict memory safety as an error. The parsers of what a widget sends keep a `Span` of the bytes, which
// needs Lifetimes. The run-time isolation checks are off where the package is a path dependency: closures handed to C
// and Dispatch run off their declared actor. Tests keep the compiler's concurrency checks only.
for target in package.targets where target.type == .regular || target.type == .test {
    if target.name == "CQuickJS" || target.name == "CQuickJSBox" { continue }
    var settings: [SwiftSetting] = [.swiftLanguageMode(.v6), .enableExperimentalFeature("Lifetimes")]
    if target.type == .regular { settings += [.strictMemorySafety(), .treatWarning("StrictMemorySafety", as: .error)] }
    if localCheckout { settings += [.unsafeFlags(["-Xfrontend", "-disable-dynamic-actor-isolation"])] }
    target.swiftSettings = settings
}

// The language features Swift 7 turns on by default, and the warnings that are errors, tests included.
for target in package.targets where (target.type == .regular || target.type == .test) && !["CQuickJS", "CQuickJSBox"].contains(target.name) {
    var settings = target.swiftSettings ?? []
    settings += [
        "ExistentialAny", "InternalImportsByDefault", "MemberImportVisibility", "NonisolatedNonsendingByDefault",
        "InferIsolatedConformances", "ImmutableWeakCaptures",
    ].map { .enableUpcomingFeature($0) }
    // A new use of one of these is an error. A deprecated call that stays says why at its declaration (@diagnose).
    settings += [
        "DeprecatedDeclaration", "ExistentialAny", "ImplicitStrongCapture", "NoUsage", "SendableClosureCaptures",
        "UnnecessaryEffectMarker", "VariableNeverMutated",
    ].map { .treatWarning($0, as: .error) }
    target.swiftSettings = settings
}

// C, C++ and Objective-C: a deprecated call is an error; one that stays says why, in a pragma around it.
for target in package.targets where ["CQuickJS", "CQuickJSBox"].contains(target.name) {
    target.cSettings = (target.cSettings ?? []) + [.unsafeFlags(["-Werror=deprecated-declarations"])]
    target.cxxSettings = (target.cxxSettings ?? []) + [.unsafeFlags(["-Werror=deprecated-declarations"])]
}

if optimizesDebug {
    for target in package.targets where target.type == .regular && target.name != "CQuickJS" {
        target.swiftSettings = (target.swiftSettings ?? []) + [.unsafeFlags(["-O"], .when(configuration: .debug))]
    }
}
