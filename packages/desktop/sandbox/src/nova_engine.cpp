// The Nova engine behind QuickJSContext (quickjs_engine.h): the QuickJSEngine over `NovaContext` (nova_context.cpp), which is
// where the engine's C interface (nova_engine.h of the nova_embed_ffi crate) is used: scripts and arguments go in as UTF-8
// copies, a host function receives copies and never calls back into the engine, and our bundles are compiled from source
// once per process (`nova_script_compile`) instead of run from the `.qbc`.
//
// The deadlines and the `interrupted` / `uncatchable` flags belong to the owning QuickJSContext. NovaContext's interrupt
// handler asks the owner (`pollInterrupt`) on every poll, as the Android line's adapter does, so a deadline the owner
// changes in the middle of a call (inProcessStop, a spent query limit, a layout query's wait) is seen at the next poll;
// the flags the engine set are handed back to the owner after each call.
//
// Compiled only into builds that link the library (TW_NOVA_ENGINE); elsewhere a Nova context fails closed
// (quickjs_context.cpp), as the Android line's nova_engine.cpp does.
#include "quickjs_engine.h"

#ifdef TW_NOVA_ENGINE

#include "twidget/nova_context.h"

#include "nova_engine.h"

#include <exception>
#include <string>

namespace twidget {

namespace {

bool enforcesLimits() {
    const uint32_t all = NOVA_LIMIT_INTERRUPT | NOVA_LIMIT_HEAP | NOVA_LIMIT_STACK;
    return (nova_embed_limits() & all) == all;
}

class NovaEngine final : public QuickJSEngine {
public:
    NovaEngine(QuickJSContext& owner, std::unique_ptr<NovaContext> context) : owner_(owner), context_(std::move(context)) {
        QuickJSContext* ownerPtr = &owner_;
        context_->poll = [ownerPtr] { return ownerPtr->pollInterrupt(); };
    }

    static std::unique_ptr<QuickJSEngine> create(QuickJSContext& owner, size_t memoryLimitBytes, size_t maxStackBytes, std::string& reason) {
        if (!enforcesLimits()) {
            reason = "this build of the Nova engine does not enforce its limits (" + std::to_string(nova_embed_limits()) + " of 7)";
            return nullptr;
        }
        try {
            return std::make_unique<NovaEngine>(owner, std::make_unique<NovaContext>(memoryLimitBytes, maxStackBytes));
        } catch (const std::exception& e) {
            reason = e.what();
            if (reason.empty()) reason = "the Nova engine could not be created";
            return nullptr;
        }
    }

    std::string description() const override { return nova_embed_version(); }

    size_t memoryUsed() const override { return context_->memoryUsed(); }

    void registerFunction(const std::string& name, QuickJSContext::HostFunction fn) override {
        context_->registerFunction(name, std::move(fn));
    }

    JSResult evaluate(const std::string& code, const std::string& filename, bool asModule) override {
        Call call(*this);
        return context_->evaluate(code, filename, asModule);
    }

    bool evaluateBundle(const std::string& source, const std::string& filename) override {
        Call call(*this);
        return context_->evaluateBundle(source, filename);
    }

    JSResult evaluateBytecode(const std::vector<uint8_t>&, const std::string&) override {
        throw JSError("the Nova engine does not run QuickJS bytecode");
    }

    std::vector<uint8_t> compileBytecode(const std::string&, const std::string&) override {
        throw JSError("the Nova engine does not compile QuickJS bytecode");
    }

    bool captureGlobalFunction(const std::string& name) override {
        Call call(*this);
        return context_->captureGlobalFunction(name);
    }

    JSResult call(const std::string& name, const std::vector<std::string>& args) override {
        Call call(*this);
        return context_->call(name, args);
    }

    bool hasPendingJob() const override { return context_->hasPendingJob(); }

    bool executePendingJob(const std::function<void(const JSError&)>& onError) override {
        Call call(*this);
        return context_->executePendingJob(onError);
    }

private:
    /// One call into the engine: the flags are reset on the way in, and the ones the engine set come back, however the call ends.
    class Call {
    public:
        explicit Call(NovaEngine& engine) : engine_(engine) {
            NovaContext& nova = *engine_.context_;
            nova.interrupted = false;
            nova.uncatchable = false;
        }
        ~Call() {
            NovaContext& nova = *engine_.context_;
            if (nova.interrupted) engine_.owner_.interrupted = true;
            engine_.owner_.uncatchable = nova.uncatchable;
        }
        Call(const Call&) = delete;
        Call& operator=(const Call&) = delete;

    private:
        NovaEngine& engine_;
    };

    QuickJSContext& owner_;
    std::unique_ptr<NovaContext> context_;
};

} // namespace

bool novaAvailable() { return enforcesLimits(); }

std::string novaDescription() { return NovaContext::engineVersion(); }

std::unique_ptr<QuickJSEngine> makeNovaEngine(QuickJSContext& owner, size_t memoryLimitBytes, size_t maxStackBytes, std::string& reason) {
    return NovaEngine::create(owner, memoryLimitBytes, maxStackBytes, reason);
}

} // namespace twidget

#else // !TW_NOVA_ENGINE

namespace twidget {

bool novaAvailable() { return false; }

std::string novaDescription() { return {}; }

std::unique_ptr<QuickJSEngine> makeNovaEngine(QuickJSContext&, size_t, size_t, std::string& reason) {
    reason = "the Nova engine is not part of this build";
    return nullptr;
}

} // namespace twidget

#endif
