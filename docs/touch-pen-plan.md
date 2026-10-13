# Touch and Pencil plan

Follows `touch-pen-audit.md`. Design reviewed by an Opus consultant; its findings are folded in below.

## Host support is a prerequisite
Native touch and pen events only work if the host advertises `LI_FF_PEN_TOUCH_EVENTS` (Sunshine feature flag `platform_caps::pen_touch`). I checked ~/Dev/Vibepollo's source:
- Windows 10 1809+ host: advertises it when `native_pen_touch` is on (synthetic pointer devices).
- Linux host: advertises it (inputtino).
- macOS host (Vibepollo): does not. `touch_update` and `pen_update` are empty stubs and `get_capabilities()` returns 0. A separate Vibepollo task is written up in `vibepollo-macos-touch-pen-prompt.md`.

Decision (Ben): client only. Everything is gated on `LiGetHostFeatureFlags()` and falls back to today's behavior, so against a Mac host nothing changes.

## Protocol layer
No moonlight-common-c update is needed. The bundled commit (f900dd47, 2026-09-26) has `LiSendTouchEvent`, `LiSendPenEvent`, the eraser and button constants, and `LiGetHostFeatureFlags`.

## Changes, in order
1. **Settings.** New Core Data model version `Moonlight v1.11` with `pencilAsPen` (Boolean, default YES; lightweight migration). Plumbed through `DataManager`, `TemporarySettings`, and `SettingsViewController`, with a "Treat Pencil as Pen" row at the bottom of the iPhone and iPad settings storyboards. Touch Mode (Touchpad or Touchscreen) already exists and is reused as the Direct/Trackpad switch.
2. **Coordinates.** A touch-specific normalizer: aspect-fit video rect from `getVideoAreaSize`, result clamped to 0..1. No 1 px edge nudge (that exists for mouse Aero Snap). A touch that begins in the letterbox bars is ignored, with about 8 pt tolerance so edge swipes from the bezel still work. Touches that begin inside the video and drift out are clamped and kept.
3. **Direct multi-touch** (Touchscreen mode and host flag). Fingers go to `LiSendTouchEvent` instead of mouse emulation. Each live `UITouch` gets the lowest free pointer ID; IDs are freed explicitly on UP and CANCEL. DOWN, MOVE, UP, and CANCEL only (fingers never hover). UP carries the final position because MOVEs are unreliable. One MOVE per touch per `touchesMoved`; touch packets are not batched by common-c, so coalesced finger samples would risk overflowing its 150-packet queue.
4. **Pencil** (host flag and "Treat Pencil as Pen"). `LiSendPenEvent` with:
   - Pressure `force / maxForce / max(sin(altitude), sin 15°)`, NaN-guarded and clamped to 0..1, with a 0.001 floor on pen DOWN and MOVE because 0.0 means "unknown" in the protocol.
   - Tilt and rotation from altitude and azimuth.
   - Coalesced touches for pen MOVE only (the send thread merges them). Predicted touches are never sent; they can't be retracted.
   - Hover from `UIHoverGestureRecognizer`, suppressed while the pen is in contact, so a late HOVER_LEAVE can't lift the pen.
   - `UIPencilInteraction`: tap toggles the eraser tool, honoring the user's preferred tap action; squeeze (iOS 17.5+) arms the secondary barrel button for the next stroke (sent as BUTTON_ONLY if no motion).
   - Palm rejection: pen DOWN cancels active finger IDs, and new finger DOWNs are ignored while the pen is in contact or hovering.
5. **Mixed touch sets.** `touchesBegan/Moved/Ended/Cancelled` are split into pencil, native finger, and remaining touches, instead of returning early on the first pencil touch.
6. **Cancel paths.** `touchesCancelled` sends CANCEL per tracked ID. App resign-active, stream stop, and view teardown send CANCEL_ALL plus a pen CANCEL and HOVER_LEAVE and clear all state.
7. **Scroll view.** Touchscreen mode wraps the stream in a zoom and pan `UIScrollView` (`StreamFrameViewController.m`), which would cancel multi-touch. When native touch is active, its pan and pinch recognizers are disabled. Zoom stays available against hosts without native touch.
8. **Three-finger keyboard toggle.** Kept in native mode, but triggered from the touch handler on the third finger down. The host sees the three contacts as touches too. This is a known tradeoff.

## Implementation notes
- The logic lives in `StreamView.m` (iOS only), not in a new class, to avoid hand-editing `project.pbxproj` for new files and to keep the diff small. It can be split out later.
- Host feature flags are 0 until the connection exists, so they are checked at touch time, not in `setupStreamView`.

## Out of scope
- Contact-area and finger rotation (sent as unknown).
- Controller touchpad input, trackpad-mode changes, tvOS.
- Pressure curve customization and per-app pen profiles.
- Making the macOS host support touch and pen (separate Vibepollo task).
- Turning on warnings-as-errors repo-wide (new code is kept warning-free).
