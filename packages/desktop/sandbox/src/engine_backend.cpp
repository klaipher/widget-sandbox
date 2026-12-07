// Which engine a build has and which one a context asks for by default: no engine in here, so the host's side (WidgetHostOptions' defaults) reads it without linking one. The engines are quickjs_context.cpp's and nova_engine.cpp's.
#include "twidget/quickjs_context.h"

#include <cstdlib>
#include <cstring>

namespace twidget {

bool quickjsAvailable() {
#ifdef TW_NO_QUICKJS
    return false;
#else
    return true;
#endif
}

QuickJSBackend quickjsDefaultBackend() {
    if (!quickjsAvailable()) return QuickJSBackend::Nova;
    static const QuickJSBackend backend = [] {
        const char* name = std::getenv("WIDGET_SANDBOX_ENGINE");
        return name && std::strcmp(name, "nova") == 0 ? QuickJSBackend::Nova : QuickJSBackend::Native;
    }();
    return backend;
}

} // namespace twidget
