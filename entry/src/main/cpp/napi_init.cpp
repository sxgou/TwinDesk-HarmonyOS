// TwinDesk HarmonyOS client: input injection bridge.
//
// All coordinates are in the space the display reports through
// display.getDefaultDisplaySync() (the same numbers the injection API accepts). The ArkTS
// side owns the pointer position used for edge detection; this module only turns an
// absolute position into an injected event, keeping the pressed-button state so that drags
// stay drags.
//
// Notes from the HarmonyOS input API (verified against API 26 headers):
//   * OH_Input_InjectMouseEventGlobal() rejects x == 0 or y == 0 with 401, so every
//     position is clamped to [1, w - 1] / [1, h - 1].
//   * actionTime must be -1 so the system stamps the event with its own clock; a Unix
//     timestamp breaks gesture recognition (long press, drag).
//   * displayX/displayY and globalX/globalY must both be set, otherwise the pointer
//     is warped to the top-left corner.
//   * A wheel step needs the full AXIS_BEGIN -> AXIS_UPDATE -> AXIS_END sequence.
//   * Injection needs the user's consent (OH_Input_RequestInjection), granted once
//     through a system dialog.

#include <napi/native_api.h>
#include <multimodalinput/oh_input_manager.h>
#include <multimodalinput/oh_key_code.h>
#include <hilog/log.h>

#include <atomic>
#include <string>
#include <unordered_map>

#define TD_LOG_DOMAIN 0xD002F00
#define TD_LOG_TAG "TwinDesk"
#define TD_LOGI(...) OH_LOG_Print(LOG_APP, LOG_INFO, TD_LOG_DOMAIN, TD_LOG_TAG, __VA_ARGS__)
#define TD_LOGE(...) OH_LOG_Print(LOG_APP, LOG_ERROR, TD_LOG_DOMAIN, TD_LOG_TAG, __VA_ARGS__)

namespace {

std::atomic<int32_t> g_screenW{1920};
std::atomic<int32_t> g_screenH{1080};
std::atomic<int32_t> g_pointerX{960};
std::atomic<int32_t> g_pointerY{540};
std::atomic<bool> g_buttonDown[5] = {false, false, false, false, false};
std::atomic<int32_t> g_authStatus{-1};

int32_t ClampX(int32_t x) {
    const int32_t w = g_screenW.load();
    if (x < 1) return 1;
    if (x > w - 1) return w - 1;
    return x;
}

int32_t ClampY(int32_t y) {
    const int32_t h = g_screenH.load();
    if (y < 1) return 1;
    if (y > h - 1) return h - 1;
    return y;
}

// A move at (x, y) with the currently held button, if any. Returns an Input_Result.
int32_t InjectMoveAt(int32_t x, int32_t y) {
    x = ClampX(x);
    y = ClampY(y);
    struct Input_MouseEvent *ev = OH_Input_CreateMouseEvent();
    if (ev == nullptr) {
        return -1;
    }
    OH_Input_SetMouseEventAction(ev, MOUSE_ACTION_MOVE);
    OH_Input_SetMouseEventDisplayX(ev, x);
    OH_Input_SetMouseEventDisplayY(ev, y);
    OH_Input_SetMouseEventGlobalX(ev, x);
    OH_Input_SetMouseEventGlobalY(ev, y);
    for (int32_t b = 0; b < 5; ++b) {
        if (g_buttonDown[b].load()) {
            OH_Input_SetMouseEventButton(ev, b);
            break;
        }
    }
    OH_Input_SetMouseEventActionTime(ev, -1);
    const int32_t ret = OH_Input_InjectMouseEventGlobal(ev);
    OH_Input_DestroyMouseEvent(&ev);
    if (ret != INPUT_SUCCESS) {
        TD_LOGE("inject move(%{public}d,%{public}d) failed ret=%{public}d", x, y, ret);
    }
    return ret;
}

int32_t InjectButtonAt(int32_t x, int32_t y, int32_t button, bool down) {
    if (button < 0 || button > 4) {
        return -1;
    }
    x = ClampX(x);
    y = ClampY(y);
    struct Input_MouseEvent *ev = OH_Input_CreateMouseEvent();
    if (ev == nullptr) {
        return -1;
    }
    OH_Input_SetMouseEventAction(ev, down ? MOUSE_ACTION_BUTTON_DOWN : MOUSE_ACTION_BUTTON_UP);
    OH_Input_SetMouseEventButton(ev, button);
    OH_Input_SetMouseEventDisplayX(ev, x);
    OH_Input_SetMouseEventDisplayY(ev, y);
    OH_Input_SetMouseEventGlobalX(ev, x);
    OH_Input_SetMouseEventGlobalY(ev, y);
    OH_Input_SetMouseEventActionTime(ev, -1);
    const int32_t ret = OH_Input_InjectMouseEventGlobal(ev);
    OH_Input_DestroyMouseEvent(&ev);
    if (ret == INPUT_SUCCESS) {
        g_buttonDown[button].store(down);
    } else {
        TD_LOGE("inject button %{public}d %{public}s failed ret=%{public}d", button, down ? "down" : "up", ret);
    }
    return ret;
}

// One axis pass: the API wants a begin/update/end trio, with the value on each.
int32_t InjectAxis(int32_t x, int32_t y, int32_t axisType, float axisValue) {
    const int32_t actions[3] = {MOUSE_ACTION_AXIS_BEGIN, MOUSE_ACTION_AXIS_UPDATE, MOUSE_ACTION_AXIS_END};
    for (const int32_t action : actions) {
        struct Input_MouseEvent *ev = OH_Input_CreateMouseEvent();
        if (ev == nullptr) {
            return -1;
        }
        OH_Input_SetMouseEventAction(ev, action);
        OH_Input_SetMouseEventAxisType(ev, axisType);
        OH_Input_SetMouseEventAxisValue(ev, axisValue);
        OH_Input_SetMouseEventButton(ev, MOUSE_BUTTON_NONE);
        OH_Input_SetMouseEventDisplayX(ev, ClampX(x));
        OH_Input_SetMouseEventDisplayY(ev, ClampY(y));
        OH_Input_SetMouseEventGlobalX(ev, ClampX(x));
        OH_Input_SetMouseEventGlobalY(ev, ClampY(y));
        OH_Input_SetMouseEventActionTime(ev, -1);
        const int32_t ret = OH_Input_InjectMouseEventGlobal(ev);
        OH_Input_DestroyMouseEvent(&ev);
        if (ret != INPUT_SUCCESS) {
            TD_LOGE("inject axis %{public}d action=%{public}d failed ret=%{public}d", axisType, action, ret);
            return ret;
        }
    }
    return INPUT_SUCCESS;
}

// dx/dy are in vp: positive dy scrolls up, positive dx scrolls left. Both axes are sent when
// both are non-zero (a trackpad scrolls diagonally).
int32_t InjectWheelAt(int32_t x, int32_t y, double dx, double dy) {
    int32_t result = INPUT_SUCCESS;
    if (dy != 0) {
        const double clamped = dy > 8000.0 ? 8000.0 : (dy < -8000.0 ? -8000.0 : dy);
        result = InjectAxis(x, y, MOUSE_AXIS_SCROLL_VERTICAL, static_cast<float>(clamped));
    }
    if (result == INPUT_SUCCESS && dx != 0) {
        const double clamped = dx > 8000.0 ? 8000.0 : (dx < -8000.0 ? -8000.0 : dx);
        result = InjectAxis(x, y, MOUSE_AXIS_SCROLL_HORIZONTAL, static_cast<float>(clamped));
    }
    return result;
}

int32_t InjectKeyRaw(int32_t keyCode, bool down) {
    if (keyCode < 0) {
        return -1;
    }
    struct Input_KeyEvent *ke = OH_Input_CreateKeyEvent();
    if (ke == nullptr) {
        return -1;
    }
    OH_Input_SetKeyEventAction(ke, down ? KEY_ACTION_DOWN : KEY_ACTION_UP);
    OH_Input_SetKeyEventKeyCode(ke, keyCode);
    OH_Input_SetKeyEventActionTime(ke, -1);
    const int32_t ret = OH_Input_InjectKeyEvent(ke);
    OH_Input_DestroyKeyEvent(&ke);
    if (ret != INPUT_SUCCESS) {
        TD_LOGE("inject key %{public}d %{public}s failed ret=%{public}d", keyCode, down ? "down" : "up", ret);
    }
    return ret;
}

void OnInjectionAuthorized(Input_InjectionStatus status) {
    g_authStatus.store(static_cast<int32_t>(status));
    TD_LOGI("injection authorization status: %{public}d", static_cast<int32_t>(status));
}

// DOM KeyboardEvent.code -> HarmonyOS key code. TwinDesk sends physical key names,
// so this is a straight lookup; the receiver's layout decides what the key types.
int32_t CodeToKeyCode(const std::string &code) {
    static const std::unordered_map<std::string, int32_t> keyMap = {
        // letters
        {"KeyA", KEYCODE_A}, {"KeyB", KEYCODE_B}, {"KeyC", KEYCODE_C}, {"KeyD", KEYCODE_D},
        {"KeyE", KEYCODE_E}, {"KeyF", KEYCODE_F}, {"KeyG", KEYCODE_G}, {"KeyH", KEYCODE_H},
        {"KeyI", KEYCODE_I}, {"KeyJ", KEYCODE_J}, {"KeyK", KEYCODE_K}, {"KeyL", KEYCODE_L},
        {"KeyM", KEYCODE_M}, {"KeyN", KEYCODE_N}, {"KeyO", KEYCODE_O}, {"KeyP", KEYCODE_P},
        {"KeyQ", KEYCODE_Q}, {"KeyR", KEYCODE_R}, {"KeyS", KEYCODE_S}, {"KeyT", KEYCODE_T},
        {"KeyU", KEYCODE_U}, {"KeyV", KEYCODE_V}, {"KeyW", KEYCODE_W}, {"KeyX", KEYCODE_X},
        {"KeyY", KEYCODE_Y}, {"KeyZ", KEYCODE_Z},
        // digits
        {"Digit0", KEYCODE_0}, {"Digit1", KEYCODE_1}, {"Digit2", KEYCODE_2}, {"Digit3", KEYCODE_3},
        {"Digit4", KEYCODE_4}, {"Digit5", KEYCODE_5}, {"Digit6", KEYCODE_6}, {"Digit7", KEYCODE_7},
        {"Digit8", KEYCODE_8}, {"Digit9", KEYCODE_9},
        // punctuation
        {"Backquote", KEYCODE_GRAVE}, {"Minus", KEYCODE_MINUS}, {"Equal", KEYCODE_EQUALS},
        {"BracketLeft", KEYCODE_LEFT_BRACKET}, {"BracketRight", KEYCODE_RIGHT_BRACKET},
        {"Backslash", KEYCODE_BACKSLASH}, {"Semicolon", KEYCODE_SEMICOLON},
        {"Quote", KEYCODE_APOSTROPHE}, {"Comma", KEYCODE_COMMA}, {"Period", KEYCODE_PERIOD},
        {"Slash", KEYCODE_SLASH}, {"IntlBackslash", KEYCODE_102ND}, {"IntlRo", KEYCODE_RO},
        {"IntlYen", KEYCODE_YEN},
        // editing / navigation
        {"Escape", KEYCODE_ESCAPE}, {"Tab", KEYCODE_TAB}, {"Space", KEYCODE_SPACE},
        {"Enter", KEYCODE_ENTER}, {"Backspace", KEYCODE_DEL}, {"Delete", KEYCODE_FORWARD_DEL},
        {"Insert", KEYCODE_INSERT}, {"Home", KEYCODE_MOVE_HOME}, {"End", KEYCODE_MOVE_END},
        {"PageUp", KEYCODE_PAGE_UP}, {"PageDown", KEYCODE_PAGE_DOWN},
        {"ArrowUp", KEYCODE_DPAD_UP}, {"ArrowDown", KEYCODE_DPAD_DOWN},
        {"ArrowLeft", KEYCODE_DPAD_LEFT}, {"ArrowRight", KEYCODE_DPAD_RIGHT},
        {"ContextMenu", KEYCODE_MENU}, {"PrintScreen", KEYCODE_SYSRQ}, {"Pause", KEYCODE_BREAK},
        // modifiers
        {"ShiftLeft", KEYCODE_SHIFT_LEFT}, {"ShiftRight", KEYCODE_SHIFT_RIGHT},
        {"ControlLeft", KEYCODE_CTRL_LEFT}, {"ControlRight", KEYCODE_CTRL_RIGHT},
        {"AltLeft", KEYCODE_ALT_LEFT}, {"AltRight", KEYCODE_ALT_RIGHT},
        {"MetaLeft", KEYCODE_META_LEFT}, {"MetaRight", KEYCODE_META_RIGHT},
        {"OSLeft", KEYCODE_META_LEFT}, {"OSRight", KEYCODE_META_RIGHT},
        {"CapsLock", KEYCODE_CAPS_LOCK}, {"NumLock", KEYCODE_NUM_LOCK},
        {"ScrollLock", KEYCODE_SCROLL_LOCK},
        // function keys
        {"F1", KEYCODE_F1}, {"F2", KEYCODE_F2}, {"F3", KEYCODE_F3}, {"F4", KEYCODE_F4},
        {"F5", KEYCODE_F5}, {"F6", KEYCODE_F6}, {"F7", KEYCODE_F7}, {"F8", KEYCODE_F8},
        {"F9", KEYCODE_F9}, {"F10", KEYCODE_F10}, {"F11", KEYCODE_F11}, {"F12", KEYCODE_F12},
        // numpad
        {"Numpad0", KEYCODE_NUMPAD_0}, {"Numpad1", KEYCODE_NUMPAD_1}, {"Numpad2", KEYCODE_NUMPAD_2},
        {"Numpad3", KEYCODE_NUMPAD_3}, {"Numpad4", KEYCODE_NUMPAD_4}, {"Numpad5", KEYCODE_NUMPAD_5},
        {"Numpad6", KEYCODE_NUMPAD_6}, {"Numpad7", KEYCODE_NUMPAD_7}, {"Numpad8", KEYCODE_NUMPAD_8},
        {"Numpad9", KEYCODE_NUMPAD_9}, {"NumpadAdd", KEYCODE_NUMPAD_ADD},
        {"NumpadSubtract", KEYCODE_NUMPAD_SUBTRACT}, {"NumpadMultiply", KEYCODE_NUMPAD_MULTIPLY},
        {"NumpadDivide", KEYCODE_NUMPAD_DIVIDE}, {"NumpadDecimal", KEYCODE_NUMPAD_DOT},
        {"NumpadEnter", KEYCODE_NUMPAD_ENTER}, {"NumpadEqual", KEYCODE_NUMPAD_EQUALS},
        // media / system
        {"AudioVolumeUp", KEYCODE_VOLUME_UP}, {"AudioVolumeDown", KEYCODE_VOLUME_DOWN},
        {"AudioVolumeMute", KEYCODE_VOLUME_MUTE}, {"MediaPlayPause", KEYCODE_MEDIA_PLAY_PAUSE},
        {"MediaStop", KEYCODE_MEDIA_STOP}, {"MediaTrackNext", KEYCODE_MEDIA_NEXT},
        {"MediaTrackPrevious", KEYCODE_MEDIA_PREVIOUS}, {"Power", KEYCODE_POWER},
        {"Sleep", KEYCODE_SLEEP},
    };
    const auto it = keyMap.find(code);
    return it == keyMap.end() ? -1 : it->second;
}

// ---- N-API plumbing ----

napi_value MakeInt(napi_env env, int32_t value) {
    napi_value out = nullptr;
    napi_create_int32(env, value, &out);
    return out;
}

napi_value MakeBool(napi_env env, bool value) {
    napi_value out = nullptr;
    napi_get_boolean(env, value, &out);
    return out;
}

napi_value MakePoint(napi_env env, int32_t x, int32_t y) {
    napi_value obj = nullptr;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "x", MakeInt(env, x));
    napi_set_named_property(env, obj, "y", MakeInt(env, y));
    return obj;
}

bool ArgInt(napi_env env, napi_value v, int32_t *out) {
    napi_valuetype type = napi_undefined;
    napi_typeof(env, v, &type);
    if (type != napi_number) return false;
    return napi_get_value_int32(env, v, out) == napi_ok;
}

bool ArgDouble(napi_env env, napi_value v, double *out) {
    napi_valuetype type = napi_undefined;
    napi_typeof(env, v, &type);
    if (type != napi_number) return false;
    return napi_get_value_double(env, v, out) == napi_ok;
}

bool ArgString(napi_env env, napi_value v, std::string *out) {
    napi_valuetype type = napi_undefined;
    napi_typeof(env, v, &type);
    if (type != napi_string) return false;
    size_t len = 0;
    if (napi_get_value_string_utf8(env, v, nullptr, 0, &len) != napi_ok) return false;
    out->resize(len + 1);
    size_t copied = 0;
    if (napi_get_value_string_utf8(env, v, out->data(), len + 1, &copied) != napi_ok) return false;
    out->resize(copied);
    return true;
}

napi_value SetScreen(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t w = 0;
    int32_t h = 0;
    if (argc < 2 || !ArgInt(env, args[0], &w) || !ArgInt(env, args[1], &h) || w < 2 || h < 2) {
        return MakeBool(env, false);
    }
    g_screenW.store(w);
    g_screenH.store(h);
    g_pointerX.store(ClampX(g_pointerX.load()));
    g_pointerY.store(ClampY(g_pointerY.load()));
    return MakeBool(env, true);
}

napi_value MoveTo(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t x = 0;
    int32_t y = 0;
    if (argc < 2 || !ArgInt(env, args[0], &x) || !ArgInt(env, args[1], &y)) {
        return MakePoint(env, g_pointerX.load(), g_pointerY.load());
    }
    const int32_t ret = InjectMoveAt(x, y);
    if (ret == INPUT_SUCCESS) {
        g_pointerX.store(ClampX(x));
        g_pointerY.store(ClampY(y));
    }
    napi_value out = MakePoint(env, g_pointerX.load(), g_pointerY.load());
    napi_set_named_property(env, out, "ok", MakeBool(env, ret == INPUT_SUCCESS));
    return out;
}

napi_value Button(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t button = 0;
    bool down = false;
    if (argc < 2 || !ArgInt(env, args[0], &button)) {
        return MakeBool(env, false);
    }
    napi_valuetype t = napi_undefined;
    napi_typeof(env, args[1], &t);
    if (t == napi_boolean) {
        napi_get_value_bool(env, args[1], &down);
    } else {
        int32_t v = 0;
        down = ArgInt(env, args[1], &v) && v != 0;
    }
    const int32_t ret = InjectButtonAt(g_pointerX.load(), g_pointerY.load(), button, down);
    return MakeBool(env, ret == INPUT_SUCCESS);
}

napi_value Wheel(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    double dx = 0;
    double dy = 0;
    if (argc >= 1) ArgDouble(env, args[0], &dx);
    if (argc >= 2) ArgDouble(env, args[1], &dy);
    const int32_t ret = InjectWheelAt(g_pointerX.load(), g_pointerY.load(), dx, dy);
    return MakeBool(env, ret == INPUT_SUCCESS);
}

napi_value Key(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    std::string code;
    bool down = false;
    if (argc < 2 || !ArgString(env, args[0], &code)) {
        return MakeBool(env, false);
    }
    napi_valuetype t = napi_undefined;
    napi_typeof(env, args[1], &t);
    if (t == napi_boolean) {
        napi_get_value_bool(env, args[1], &down);
    } else {
        int32_t v = 0;
        down = ArgInt(env, args[1], &v) && v != 0;
    }
    const int32_t keyCode = CodeToKeyCode(code);
    if (keyCode < 0) {
        return MakeBool(env, false);
    }
    return MakeBool(env, InjectKeyRaw(keyCode, down) == INPUT_SUCCESS);
}

napi_value RequestAuthorization(napi_env env, napi_callback_info info) {
    (void)info;
    const Input_Result ret = OH_Input_RequestInjection(OnInjectionAuthorized);
    TD_LOGI("OH_Input_RequestInjection ret=%{public}d", static_cast<int32_t>(ret));
    return MakeInt(env, static_cast<int32_t>(ret));
}

napi_value QueryAuthorization(napi_env env, napi_callback_info info) {
    (void)info;
    Input_InjectionStatus status = UNAUTHORIZED;
    const Input_Result ret = OH_Input_QueryAuthorizedStatus(&status);
    const int32_t cached = g_authStatus.load();
    int32_t result = ret == INPUT_SUCCESS ? static_cast<int32_t>(status) : -1;
    if (result < 0) {
        // The query can fail transiently; the authorization callback is the other witness.
        result = cached;
    } else if (result == static_cast<int32_t>(AUTHORIZING) &&
               cached == static_cast<int32_t>(AUTHORIZED)) {
        // The callback already saw the grant; do not show "authorizing" for ever.
        result = static_cast<int32_t>(AUTHORIZED);
    }
    g_authStatus.store(result);
    return MakeInt(env, result);
}

napi_value ReleaseAll(napi_env env, napi_callback_info info) {
    (void)info;
    for (int32_t b = 0; b < 5; ++b) {
        if (g_buttonDown[b].load()) {
            InjectButtonAt(g_pointerX.load(), g_pointerY.load(), b, false);
        }
    }
    return MakeBool(env, true);
}

// The system's Caps Lock switch, so the two machines can keep their lights and letters in
// step (kvm.caps). False when the state cannot be read.
napi_value CapsLock(napi_env env, napi_callback_info info) {
    (void)info;
    struct Input_KeyState *keyState = OH_Input_CreateKeyState();
    if (keyState == nullptr) {
        return MakeBool(env, false);
    }
    OH_Input_SetKeyCode(keyState, KEYCODE_CAPS_LOCK);
    const Input_Result result = OH_Input_GetKeyState(keyState);
    const int32_t keySwitch = result == INPUT_SUCCESS ? OH_Input_GetKeySwitch(keyState) : KEY_DEFAULT;
    OH_Input_DestroyKeyState(&keyState);
    return MakeBool(env, result == INPUT_SUCCESS && keySwitch == KEY_SWITCH_ON);
}

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"setScreen", nullptr, SetScreen, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"moveTo", nullptr, MoveTo, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"button", nullptr, Button, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"wheel", nullptr, Wheel, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"key", nullptr, Key, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"requestAuthorization", nullptr, RequestAuthorization, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"queryAuthorization", nullptr, QueryAuthorization, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"releaseAll", nullptr, ReleaseAll, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"capsLock", nullptr, CapsLock, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

napi_module g_module = {
    NAPI_MODULE_VERSION,
    0,
    __FILE__,
    Init,
    "entry",
    nullptr,
    {0},
};

} // namespace

extern "C" __attribute__((constructor)) void RegisterTwinDeskModule(void) {
    napi_module_register(&g_module);
}
