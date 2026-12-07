// The JavaScript shipped with the core (built by `pnpm build:desktop` into desktop/WidgetJS): the three bundles and the bytecode of two of them (run by native QuickJS only; Nova compiles the source once per process).
#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

namespace twidget {

class SandboxResources {
public:
    /// Reads `dir`/sandbox-bundle.js, validator-bundle.js and renderer-bundle.js (optional) with each CRLF pair as LF (a lone CR and LF input as they are). Throws std::runtime_error when the sandbox or validator bundle is missing.
    static std::shared_ptr<SandboxResources> fromDirectory(const std::string& dir);

    std::string sandboxBundle;
    std::string validatorBundle;
    std::string rendererBundle;
    /// Precompiled bytecode of the sandbox and validator bundles (`.qbc` next to the `.js`, built together; empty when not shipped).
    std::vector<uint8_t> sandboxBytecode;
    std::vector<uint8_t> validatorBytecode;
};

} // namespace twidget
