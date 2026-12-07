// Thin C++ wrapper over the Nova engine (TelegramMessenger/nova-safe) through the C interface of its nova_embed_ffi crate (nova_engine.h): one engine, one realm, string-based host functions; scripts, arguments and results cross as copies, and all methods must be called from the JSThread that owns the context. It is the Nova engine behind `QuickJSContext` (nova_engine.cpp); the types it shares with that facade (JSError, HostReturn, JSResult) are declared in quickjs_context.h. Compiled only into builds that link the library (TW_NOVA_ENGINE).
#pragma once

#include "twidget/quickjs_context.h"

#include <cstdint>
#include <functional>
#include <limits>
#include <string>
#include <vector>

struct nova_engine;

namespace twidget {

class NovaContext {
public:
    using HostFunction = std::function<HostReturn(const std::vector<std::string>&)>;

    /// "nova_embed <version> (nova <commit>)".
    static std::string engineVersion();

    /// `maxStackBytes` must stay below the real stack of the thread that enters JS (JSThread: 8 MB); the engine's JavaScript gets three quarters of it, counted from each call into the engine. Throws JSError when the engine cannot be created or does not enforce its interrupt, heap and stack limits.
    explicit NovaContext(size_t memoryLimitBytes, size_t maxStackBytes = size_t(384) << 10);
    ~NovaContext();
    NovaContext(const NovaContext&) = delete;
    NovaContext& operator=(const NovaContext&) = delete;

    /// Interrupt deadline in `now()` seconds; +inf disables it.
    double deadline = std::numeric_limits<double>::infinity();
    /// Set by the interrupt handler when the deadline fired; reset by the caller.
    bool interrupted = false;
    /// Whether the error the last call threw is one script cannot catch (out of memory, the interrupt, a host function's failure, an engine fault).
    bool uncatchable = false;

    /// When set, the interrupt handler asks it instead of reading `deadline` and `cpuDeadline`: true stops the script and sets `interrupted`. The owning QuickJSContext sets it, so a deadline changed in the middle of a call (a stopped widget, a spent query limit, a layout query's wait) reaches the engine at its next poll.
    std::function<bool()> poll;

    /// Interrupt deadline in `threadCpuTime()` seconds of the thread running JS; +inf disables it.
    double cpuDeadline = std::numeric_limits<double>::infinity();

    /// Monotonic seconds (steady clock), the clock `deadline` is measured on.
    static double now();
    /// CPU seconds consumed by the calling thread; unaffected by how busy the machine is.
    static double threadCpuTime();

    size_t memoryUsed() const;

    /// Exposes `name(...)` to the sandbox, `name` an identifier. Arguments arrive as strings (numbers are formatted), at most eight of them.
    void registerFunction(const std::string& name, HostFunction fn);

    JSResult evaluate(const std::string& code, const std::string& filename, bool asModule = false);
    /// Runs one of our own bundles from code compiled once per process and shared by every context; false when it could not be shared and was evaluated from `source` instead. Never for widget code.
    bool evaluateBundle(const std::string& source, const std::string& filename);
    /// Calls the global function `name` with string arguments.
    JSResult call(const std::string& name, const std::vector<std::string>& args = {});

    /// Keeps a private reference to the global function `name`; `call(name)` uses it from then on, even after the global is deleted.
    bool captureGlobalFunction(const std::string& name);

    bool hasPendingJob() const;
    /// Runs one queued promise job, if any (false: the queue was empty). An error thrown by the job goes to `onError`.
    bool executePendingJob(const std::function<void(const JSError&)>& onError);

private:
    enum class Failure { None, Memory, Other };

    void enter();
    /// The value of a finished call, or its error thrown as JSError; frees `result`.
    JSResult finish(int status, void* result);

    nova_engine* engine_ = nullptr;
    size_t memoryLimit_ = 0;
    std::vector<HostFunction> functions_;
    /// A host function threw: nothing more reaches the host and the running script is ended.
    Failure failure_ = Failure::None;
    std::string failureText_;
    friend struct NovaTrampoline;
};

} // namespace twidget
