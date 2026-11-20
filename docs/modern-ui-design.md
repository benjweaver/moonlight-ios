# Modern UI design

This is the plan for reworking Moonlight's iOS and iPadOS interface. It says what each screen
is for, how it should look and behave, and which files belong to which piece of work, so that
several people (or agents) can work on it at once and end up with one app.

## Goals

- Look and behave like a current iPhone and iPad app: system navigation bars and sheets, system
  colors and materials, SF Symbols, Dynamic Type. On iOS 26 and later the system bars get Liquid
  Glass by themselves, as long as the app doesn't paint over them.
- Follow Apple's Human Interface Guidelines. Where this document and the guidelines differ, the
  guidelines win.
- Keep everything that works: discovery, pairing, streaming, controllers, and every setting.
  This is a new interface on the same engine, not a rewrite of the engine.
- Minimum iOS and iPadOS is 17.0. Newer APIs are fine behind `if #available`.

## Rules for every screen

- **Colors:** semantic system colors only (`label`, `secondaryLabel`, `systemGroupedBackground`,
  `tintColor`, and the helpers in `Theme.swift`). No hard-coded grays. Both light and dark
  appearance must look right; the app no longer forces one.
- **Contrast:** text and icons at least 4.5:1 against what is behind them, in both appearances
  and on top of artwork. Measure it; don't judge by eye.
- **Type:** Dynamic Type text styles (`.headline`, `.body`, `.footnote`, and so on). No fixed font
  sizes. Layouts must hold up at the largest accessibility size without clipped or overlapping text.
- **Touch targets:** at least 44 by 44 points.
- **Shapes:** continuous corners, radii from `Theme.Radius`. Spacing from `Theme.Space`.
- **Icons:** SF Symbols. Use the bundled PNG icons only where no symbol fits.
- **Accessibility:** every control has a VoiceOver label; state is never shown by color alone
  (pair it with a symbol or text); the screens work with a hardware keyboard.
- **Words:** plain and specific. Say what happened and what to do. Sentence case for labels and
  buttons. "Computer" for a host PC or Mac in user-facing text.
- **No new dependencies.** UIKit and SwiftUI only.

## Screens

### Computers (the first screen)

A navigation stack whose root lists the computers Moonlight knows.

- Large title "Computers". A grid of cards that adapts to width: two columns on a phone in
  portrait, more on wider screens.
- A card shows the computer's name, a symbol for its state, and that state in words: "Online",
  "Offline", "Not paired", "Checking…". Offline cards are dimmed but still readable.
- Tap an online, paired computer to open its apps. Tap an unpaired one to start pairing. Touch
  and hold for a context menu: Wake, Test Connection, Remove, and the rest of what the old long
  press offered.
- Toolbar: Add Computer (plus) and Settings (gear). Settings opens as a sheet. The old slide-out
  drawer (`SWRevealViewController`) goes away.
- Empty state: a `ContentUnavailableView`-style message that Moonlight is looking for computers
  on the network, with an Add Computer button. Searching is shown by a small progress indicator,
  not a full-screen spinner.
- Pull to refresh re-runs discovery.

### Apps (after choosing a computer)

Pushed onto the same navigation stack, titled with the computer's name.

- A grid of box art at 3:4 with the app's name beneath it. Art that hasn't loaded shows a
  placeholder with the name, not a blank square.
- The running app is marked with a "Running" badge and sorts first. Tapping it resumes; its
  context menu offers Resume and Quit.
- Starting a stream shows progress on the stream screen, not a blocking alert here.

### Settings

A sheet with a navigation bar ("Settings", Done), built as a grouped form.

- Sections, in this order: Video (resolution, frame rate, bitrate, codec, HDR, frame pacing),
  Touch and Pointer (touch mode, Apple Pencil, host keys placement), Controllers (on-screen
  controls, multi-controller, button swap), Audio (configuration, play on computer), Advanced
  (optimize game settings, statistics overlay, and anything left over).
- Each setting has a clear label and, where it isn't obvious, one line of footer text saying
  what it does.
- Resolution keeps every choice the old screen had, including Safe Area, Full, and Custom, and
  shows the resulting size in pixels.
- Bitrate is a slider that shows its value, with the same range and the same automatic default
  as before.
- **Host keys placement** is new here: "In the black bars", "Bar along the bottom", "Bar down
  the side". It reads and writes the user default `hostKeysPlacement` (`bars`, `bottom`, `side`),
  which the stream screen already uses.
- Changes save as they are made, through the existing `DataManager`. Nothing about how settings
  are stored changes.

### Stream

The picture, plus the pieces around it.

- **Starting:** a centered card on a dark background with the app's name, a progress indicator,
  and the current stage in words. A failure replaces it with what went wrong and Retry and Close
  buttons, not a bare alert.
- **Statistics overlay:** a small rounded panel using a material background, monospaced digits,
  readable over any picture.
- **Host keys** (the keys in the black bars or their own bar) stay as they are. See
  `StreamFrameViewController`.
- **Keyboard bar:** SF Symbols for every key on both Mac and Windows hosts (the Windows logo
  keeps its image), a held modifier shown by a filled, tinted key rather than a gray background.
- **Hints** (such as how to open the keyboard or leave the stream) appear briefly in a capsule
  and fade, instead of a fixed label.

## Who owns which files

Nobody edits `Moonlight.xcodeproj`, deletes files, or renames files; new Swift files go in
`Limelight/Modern/`, which Xcode compiles automatically. Dead code is removed after the pieces
are merged.

| Piece | Owns |
|---|---|
| Computers and Apps | `MainFrameViewController`, `UIComputerView`, `UIAppView`, `AppCollectionView`, `ComputerScrollView`, `LoadingFrameViewController`, `AppDelegate`, both storyboards, `Limelight/Modern/Hosts*.swift` and `Apps*.swift` |
| Settings | `Limelight/Modern/Settings*.swift` (including `SettingsEntry.swift`). Reads `SettingsViewController` for behavior but leaves it alone. |
| Stream | `StreamFrameViewController`, `StreamView`, `Limelight/Modern/Stream*.swift` |

`Theme.swift` is shared: read it, don't change it. If a piece needs another shared value, it
defines it in one of its own files.

The Computers screen opens Settings by presenting `ModernSettings.makeViewController()`
(`SettingsEntry.swift`). That function exists as a placeholder until the Settings piece fills
it in.

## Checking the work

Build for the iOS Simulator and look at real screenshots (`xcrun simctl io <device> screenshot`):
phone and iPad, light and dark, default and largest text size. A debug-only launch argument that
fills a screen with sample data is fine for this, as long as it is compiled out of release
builds (`#if DEBUG`).

## Round two

Changes asked for after the first pass was tried on a phone.

### Shared conventions

`Limelight/Modern/AutoStreamSize.swift` holds what the three pieces share. Read it; don't change
it.

- **Automatic resolution and frame rate.** Stored settings mark Automatic with zero: width and
  height 0, or frame rate 0. `AutoStreamSize.pixelSize(window:hostPlatform:)` and
  `AutoStreamSize.frameRate(stored:screen:)` turn those into real values. The Computers piece
  calls them when it builds the stream configuration; nothing downstream ever sees a zero.
- **User defaults** (`StreamPreferenceKeys`): `hostKeysPlacement` (`bars`, `bottom`, `side`),
  `hostKeysHidden` (Bool), `computerTapAction` (`apps` or `desktop`).
- `AutoStreamSize.showsHostKeys(hostPlatform:)` is the one answer to "does this stream show host
  keys", and `AutoStreamSize.hostKeyBar` is the thickness of a bar kept for them (50 points).

### Stream

- **Entering and leaving a stream must be solid.** Known bug: browsing is upright on a phone
  and the stream is in landscape, and the picture stays the size it was given before the turn
  (it shows as a small picture in the bottom-left corner). The stream view, the video layer,
  the host keys, and the overlays must be laid out again whenever the view's size or safe area
  changes, and leaving and re-entering a stream any number of times must start clean.
- **Fill both key bars.** On a phone on its side, the bar with the Dynamic Island has room
  above the island as well as below it. Use both, so the two sides look balanced, and add keys
  to fill the space: with room for two above and two below the island and eight on the other
  side, that is twelve keys on a large phone. Fewer fit on smaller phones; the least important
  drop first.
- **Hiding the keys.** For games, all host keys can be hidden: from the touch-and-hold menu
  ("Hide Keys"), by tapping the screen with four fingers (which also brings them back), and from
  Settings. Hidden is `hostKeysHidden`. When hidden, a bar kept for the keys is given back to
  the picture.

### Computers and Apps

- **Desktop, directly.** Moonlight is also a remote desktop client. Each computer card has a
  way to connect straight to that computer's desktop (its app named "Desktop") without opening
  the app grid, and a way to open the app grid. `computerTapAction` chooses which of the two a
  plain tap does; the other stays one tap away on the card or in its context menu. Leaving a
  desktop stream started this way returns to Computers.
- **Settings by swipe.** Swiping in from the leading edge of the Computers screen opens
  Settings, as the old slide-out drawer did. The gear button stays.
- **Resolving Automatic.** When building the stream configuration, zeros become real values
  through `AutoStreamSize`, and the default bitrate follows the resolved size and rate.

### Settings

- Resolution gains **Automatic** ("Matches this display"), first in the list, showing the size
  it resolves to. Frame rate gains **Automatic**, showing the rate. They are stored as zeros.
- **Host keys:** a Show Host Keys switch (`hostKeysHidden`), above the placement choice.
- **Tapping a computer:** "Shows its apps" or "Connects to its desktop" (`computerTapAction`).

### Following the display (added during round two)

With Automatic resolution, the stream follows the screen it is on.

- `AutoStreamSize.pictureInsets(viewSize:safeArea:hostPlatform:)` is the single definition of
  where the picture goes on the stream screen, in either orientation. The stream screen lays the
  picture out inside those insets, and `pixelSize(...)` sizes the stream to what is left.
- `StreamConfiguration.automaticResolution` and `.automaticFrameRate` are set when the stored
  values were Automatic. The width, height, and frame rate beside them are always real values.
- When `automaticResolution` is set, the stream screen allows every orientation (not only
  landscape), and when its picture area changes size (the device is turned, an iPad window is
  resized, a key bar is added or removed) it waits for the size to settle and then reconnects to
  the same app at the new size, showing that it is resizing. A stream at a fixed resolution
  stays in landscape and never reconnects by itself.
- A stream started from an upright phone with Automatic starts upright.

### A connected display

A display connected by cable or AirPlay, which the system mirrors to, takes the stream's picture
while a stream is running (`Limelight/Modern/ExternalDisplay.swift`).

- The picture fills the display. This device keeps the touch surface, the host keys, and a
  notice saying where the picture went. When no stream is running the app shows nothing on the
  display, so the system mirrors as usual.
- With Automatic resolution or frame rate, the stream takes the display's size and rate. A fixed
  resolution is kept and fitted to the display.
- Connecting or disconnecting the display during a stream reconnects it, as a resize does,
  because the picture's layers belong to one view.
- An iPad that extends its desktop to the display (Stage Manager) is a different case: the app's
  own window moves there, and the stream follows that window's size like any other resize.

### Where the host keys go (added after round two)

- **Three groups, always together:** this app's controls (rotation lock, keyboard, touch
  mode, search), the host's system keys, and its editing keys.
- **Every key keeps its place on a phone.** The keys are laid out once, for the phone on its
  side with the island on the left: the island's bar holds the app's controls, the other bar
  the system keys below and the editing keys above. Turning the phone the other way, or
  upright, turns that layout with it, so a key is always under the same part of the hand and
  only its symbol turns.
- **Upright, the picture is the same size as on its side:** it keeps a strip at the top beside
  the island and one as tall at the bottom, and the keys go in those.
- **An iPad's bar** has the same groups in the same reading order, with a wider gap between
  groups and its extra keys on a group's outer end.
- **Rotation Lock** is the first of the app's controls: the stream stays on its side however
  the device is held, apart from the device's own lock (`streamLandscapeLock`).
- **Hiding the keys** is the four-finger tap or the touch-and-hold menu. There is no key for it.
