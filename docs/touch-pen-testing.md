# Touch and Pencil manual test checklist

Nothing here has been run yet. It needs an iPad (with an Apple Pencil for the pen sections) and a host that advertises pen and touch support: Windows 10 1809+ (Sunshine or Vibepollo with `native_pen_touch` on) or Linux Sunshine. A macOS Vibepollo host does not support this yet, so use it only for the fallback test.

Host-side check: in Windows, "Windows Ink" and touch visualizer (Settings > Accessibility > Mouse pointer and touch > "Show visual feedback around touch points") make touch points visible. Paint, Krita, or the Windows Ink Workspace show pressure and tilt.

Settings under test: Touch Mode (Touchpad or Touchscreen) and Treat Pencil as Pen (Yes or No).

## Single touch (Touchscreen mode, supported host)
- [ ] Tap a desktop icon: it selects and the pointer lands under the finger.
- [ ] Drag a window by its title bar.
- [ ] Touch near each screen edge and corner: the contact reaches the edge (e.g. a window snaps).
- [ ] Press and hold: right-click menu appears (host behavior for touch hold).

## Multi-touch
- [ ] Two-finger pinch in a touch-aware app (Maps, Photos, Edge): zooms.
- [ ] Two-finger pan scrolls.
- [ ] Five-finger touch: the touch visualizer shows five points, and lifting them one at a time releases each one.
- [ ] Put a finger down, add a second, lift the first: the second keeps tracking and nothing sticks.
- [ ] Three-finger tap still toggles the on-screen keyboard (existing gesture).

## Pencil (Treat Pencil as Pen: Yes)
- [ ] Draw in a pressure-aware app: line width follows pressure from light to hard.
- [ ] Tilt the pencil: shading or brush angle changes in an app that reads tilt.
- [ ] Rotate the pencil (barrel rotation, M2 or Pro): brush rotation follows if the app supports it.
- [ ] Pencil double-tap switches to the eraser: eraser strokes erase.
- [ ] Pencil squeeze (Pro, iPadOS 17.5+) acts as the secondary pen button on the next stroke.
- [ ] Fast scribbles stay smooth (no polygon edges) and don't lag behind the pencil.

## Hover (iPad with Pencil hover: M2 iPad Pro, iPad Pro 2024+)
- [ ] Hover the pencil above the screen: the host cursor follows without clicking.
- [ ] Hover distance changes the host's hover state in an app that reads it.
- [ ] Move from hover to contact and back with no jump or stuck button.
- [ ] Lift out of hover range: the host pointer stops (no stuck hover).
- [ ] Hover, then touch down repeatedly: the host should not flicker out of and back into hover range on each stroke. The client waits 30 ms before sending a hover leave because UIKit may end the hover just before delivering the touch; confirm that delay is enough, and if not, log the order of the two callbacks.
- [ ] Squeeze while hovering, then press down: the stroke is a right-drag (secondary button held), and the button is released after the stroke.

## Palm rejection
- [ ] Rest the palm on the screen while drawing with the Pencil in a direct-touch app: only the Pencil draws, or palm contacts are ignored by the host. Note what happens, because iPadOS does not filter touches to a custom view automatically.
- [ ] With Treat Pencil as Pen: No, the Pencil acts as a finger (legacy behavior).

## Rotation and layout
- [ ] Rotate the iPad mid-stream (portrait, landscape): coordinates stay correct after rotation.
- [ ] Split View or Stage Manager window resize: coordinates stay correct.
- [ ] Notch and safe-area devices: touches at the physical edge still reach the video edge.

## Letterboxed streams
- [ ] Stream 16:9 on a 4:3 iPad: touch a corner of the video, the host pointer lands in the same corner.
- [ ] Touch inside the black bars: the pointer clamps to the nearest video edge and doesn't leave the stream (or is ignored, per the final design in `touch-pen-plan.md`).
- [ ] Stream a 21:9 resolution: same checks.

## Cancel and robustness
- [ ] Start a stroke, then swipe up for the app switcher: no stuck contact on the host after returning.
- [ ] Start touches, then lock the screen or receive a call: no stuck contact.
- [ ] A system gesture (Control Center, notification pull-down) that cancels touches: the host sees contacts end.
- [ ] End the stream with fingers down: the next stream starts clean.

## Unsupported-host fallback
- [ ] Connect to a host that doesn't advertise pen and touch (a macOS Vibepollo host, or an older GFE/Sunshine): Touchscreen mode behaves exactly as before (mouse emulation: tap, long-press right-click, drag).
- [ ] Pencil behaves as a finger on that host.
- [ ] Touchpad mode is unchanged on every host.
- [ ] No errors, hangs, or log spam about unsupported events.

## Settings
- [ ] Treat Pencil as Pen shows in Settings on iPhone and iPad layouts and persists after restarting the app.
- [ ] Upgrading from an older build keeps existing settings and defaults Treat Pencil as Pen to Yes.
