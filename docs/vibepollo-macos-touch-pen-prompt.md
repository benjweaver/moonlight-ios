# Prompt: macOS touch and pen injection for Vibepollo

Work in ~/Dev/Vibepollo (macOS port, branch `macos-port`; make a new branch off it, e.g. `feature/macos-pen-touch`).

## Goal
The macOS host doesn't accept touch or Apple Pencil input from Moonlight clients. Implement it in `src/platform/macos/input.cpp` and advertise it, so an iPad running Moonlight (touch plus Pencil with pressure, tilt, hover, eraser, and barrel buttons) works against this host.

## What's there now
- `src/platform/macos/input.cpp`: `touch_update()` (~line 616) and `pen_update()` (~line 626) are empty stubs ("Unimplemented feature - platform_caps::pen_touch"). `get_capabilities()` (~line 726) returns 0, so clients never send pen or touch events.
- `src/platform/common.h`: `platform_caps::pen_touch = 0x01`. `src/rtsp.cpp:1941` advertises the caps as `x-ss-general.featureFlags`.
- Reference implementations to read first: `src/platform/windows/input.cpp` (synthetic pointer devices; `get_capabilities()` gates on `config::input.native_pen_touch`) and `src/platform/linux/input/inputtino.cpp`. Mirror the config option pattern for `native_pen_touch` (config.cpp/h, the web UI setting, and docs) so it can be turned off.
- `touch_input_t` / `pen_input_t` and `touch_port_t` are in `common.h`; see how the existing macOS `abs_mouse` code maps normalized coordinates through `touch_port` and `pointer_display()` (~line 86), including the virtual display and offset handling. Reuse that so multi-display and virtual display work.

## Protocol facts (moonlight-common-c)
- Coordinates are normalized 0..1 over the stream. Pressure is 0..1. For hover events the same field is distance (1.0 far, 0.0 invalid).
- Tilt is degrees from vertical, 0..90, with 0xFF unknown. Rotation is degrees 0..360, with 0xFFFF unknown.
- Event types: HOVER 0, DOWN 1, UP 2, MOVE 3, CANCEL 4, BUTTON_ONLY 5, HOVER_LEAVE 6, CANCEL_ALL 7.
- Tool types: PEN 1, ERASER 2. Pen buttons: PRIMARY 1, SECONDARY 2, TERTIARY 4.

## What to build
1. **Pen:** post tablet events with CoreGraphics. A `CGEvent` mouse event with `kCGEventSourceStateID`/subtype set to tablet (`kCGMouseEventSubtype = kCGEventMouseSubtypeTabletPoint`) and the `kCGTabletEvent*` fields (`kCGTabletEventPointPressure`, `TiltX`, `TiltY`, `Rotation`, `PointButtons`, `DeviceID`) set. Proximity events (`kCGEventTabletProximity`) on hover-enter and leave, and for tool changes (pen vs eraser). Map tilt and rotation into TiltX and TiltY (-1..1). Map the barrel buttons and eraser. Pen down and up become left mouse button down and up, with `kCGEventLeftMouseDragged` while moving down and `kCGEventMouseMoved` while hovering. Verify the exact fields against Apple's headers (CGEventTypes.h) and test in an app that reads pressure (Preview markup, Krita, Freeform, or a small Swift test app). If CGEvent tablet injection can't deliver pressure to apps, say so and stop for a decision.
2. **Touch:** macOS has no public multi-touch injection API. Look for what's possible (private `CGEvent` gesture events, `IOHIDUserDevice` virtual digitizer, or mapping to mouse and scroll or pinch gestures). Report the options and tradeoffs before building anything private or hacky; Ben prefers native, public mechanisms and no more privilege than needed. A reasonable first step is single-finger touch as an absolute mouse and two-finger scroll, with `pen_touch` advertised only if pen works.
3. **Capabilities:** return `platform_caps::pen_touch` from `get_capabilities()` when enabled and working. Make sure the Accessibility/Input permission paths already used by the macOS input code cover this.
4. **Cancel handling:** CANCEL and CANCEL_ALL must release any pressed button and send a proximity-out so nothing sticks. Clear the state when a client disconnects.
5. **Config and docs:** a `native_pen_touch` option (default on or off: ask Ben), shown in the web UI config, plus a short note in the docs.

## Rules (Ben's, from his global guide)
- Warnings are errors: fix causes, no blanket suppression.
- Match the surrounding code and style. No unrelated refactors.
- No AI attribution in commits (no Co-Authored-By, no "Generated with", no session links). Commit subjects are imperative sentence case with no prefix.
- Don't release, push to main, or publish anything. Ask before force-pushing.
- Build and test locally using the existing macOS build flow (see the project's AGENTS.md/CLAUDE.md and the `project-vibepollo-macos` notes). Say plainly what you couldn't verify. Hardware testing needs an iPad with a Pencil on the same network; Local Network is blocked for agents here, so ask Ben to turn it on in Revoke if you need to reach the iPad or the VMs.
- Ask Ben before choosing anything private-API, privileged, or user-visible.

## Client side (for context)
The Moonlight iOS client (~/Dev/moonlight-ios, branch `feature/touch-pen-input`) gates pen and touch on `LiGetHostFeatureFlags() & LI_FF_PEN_TOUCH_EVENTS`, so this host change is what turns the feature on for Mac hosts.
