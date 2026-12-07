# Wave

Control your Mac with a hand pose, through the webcam. Wave lives in the menu bar and works with
any app: it presses real keys and media keys, scrolls with the scroll wheel, and opens websites
and apps. Every gesture is a **static hand shape you hold for a moment**. Nothing depends on how
your hand moves.

Built by Mark Kasdorf as an Intro to Innovation school project. ("Wave" is a placeholder name; it
lives in one constant, `Brand.name` in `Sources/WaveCore/Brand.swift`, plus `APP_NAME` in `build.sh`.)

## Install

Requires macOS 14 or newer on an Apple Silicon Mac, and the Xcode command line tools (`xcode-select --install`).

```
git clone <this repo>
cd wave
./install.sh
```

`install.sh` builds Wave, copies it to `/Applications`, and asks two optional questions (press Return
to accept the default):

- **Panic website**: the page the open-palm pose opens. Default: `https://www.google.com`.
- **Which hand**: right (default) or left.

Both can be changed later in Settings. Then follow the short setup: allow the Camera, Accessibility
and Safari control, then practice. Wave isn't notarized; if macOS blocks the first launch,
right-click Wave and choose Open.

**Uninstall:** quit Wave from the menu, delete `/Applications/Wave.app`, and optionally remove
`~/Library/Application Support/Wave` and run `defaults delete com.marklkasdorf.wave`.

## Permissions

- **Camera**: to see your hand.
- **Accessibility**: to press keys, media keys and scroll on your behalf.
- **Safari control** (optional): lets the panic pose open a full-screen Safari window.

## Gestures

Hold a hand up to the camera and make a pose. Each pose fires **once per raise** (drop it, or lower
your hand, to fire again); 👍 / 👎 keep going while held. The same list is in the menu under
**Gestures**, and every row can be changed in **Settings**.

| Pose | Hold | Does (by default) |
|---|---|---|
| ☝️ One finger up | about 0.15 s | **Next**: Down-arrow key (advances Shorts / Reels, Google Slides, Keynote) |
| ✌️ Peace sign | about 0.2 s | Next song |
| ✊ Fist | about 0.2 s | Play / Pause |
| 👍 Thumbs up | about 0.2 s, then keeps going | **Scroll up** smoothly while held (starts at about 600 px/s, eases up to about 1500 px/s over a second; stops the instant you drop it) |
| 👎 Thumbs down | about 0.2 s, then keeps going | **Scroll down** smoothly while held |
| 🖐️ Open palm (all five fingers) | about 0.8 s | **Panic**: opens your panic website (default google.com, set at install or in Settings) in a fresh full-screen Safari window |
| 🤙 Call me (thumb + pinky out) | about 0.2 s | nothing (pick an action in Settings) |
| 3️⃣ Three fingers up | about 0.2 s | nothing (pick an action in Settings) |
| ⌃⌥W | on the keyboard | Turn Wave on or off |

While you hold an open palm a small ring fills on screen, so you can see the panic coming and cancel
it by changing pose. The panic never quits, closes or hides any other app or window.

Wave ignores a hand that is out of the frame or too small (far away, someone in the background), and a
pose has to be steady for a couple of frames before anything fires, so shapes your hand passes
through on the way to a pose don't trigger anything.

### Change what a pose does

Settings → **What each gesture does**: pick an action for each pose: Next (↓ arrow), Previous (↑
arrow), Right / Left arrow, Play / Pause, Next / Previous song, Volume up / down, Scroll up / down
(while held), Mute, Screenshot, Show desktop, Mission Control, Open website…, Open app…, or Do
nothing. **Reset to defaults** puts everything back. The cheat sheet, Practice and the on-screen
labels all follow your choices. Wave never moves the mouse pointer or clicks.

### Which hand

Setup (and Settings → **Your hand**) asks which hand you wave with. Wave only acts on that hand, so
the other one can rest on the trackpad. A left hand is reflected into right-hand space internally, so
one set of rules and one learned model serve both. If Wave ignores the right hand and reacts to the
other one, Option-click **Settings…** and switch on *Left and right are swapped*.

### Teach Wave (it learns your hand)

Setup has a ~30 second **Teach Wave** step (skippable); re-run it any time from the menu
(**Teach Wave…**) or Settings. For each gesture you get a 3-2-1, then about 1.5 seconds of capture
while you move your hand around a little; a final **Rest** round (relax your hand, scratch your
head) teaches Wave what is *not* a gesture. Wave then recognises you with a small on-device
nearest-neighbour model (`~/Library/Application Support/Wave/model.json`, landmark numbers only).
Poses you haven't taught still use the built-in rules, and with no model Wave behaves exactly as
before. Practice shows a **learned** / **rules** tag and a confidence bar, and **Wrong? Teach it**
re-teaches the gesture you were trying to make. Each session is also saved as hand-landmark JSON in
`~/Library/Application Support/Wave/recordings/teach/`. **Forget what I taught** in Settings resets it.

### Your own gestures

Settings → **What each gesture does** → **New gesture**: name it, pick an emoji and an action, then
teach it (up to 6). They fire once per raise after a short hold, just like the built-ins, and appear
in the cheat sheet, Practice and the bubble. Re-teach or delete them from their row.

### Pose bubble and sounds

When a pose is recognised a small capsule near the top of the screen shows its emoji inside a ring
that fills over the hold time. When it fires it pops and shows the action ("Next", "Play / Pause",
"Scroll ↓"); lowering your hand or changing pose cancels the ring (this is also the open-palm panic
ring). A soft tick plays on fire (not for held repeats). Settings → **Show pose bubble** and
**Sounds** turn these off.

### Panic

Wave asks macOS once for permission to control Safari during setup (Settings → **Test** next to the
open-palm row tries it any time). If you said no, the page still opens in Safari, just not full
screen, and the menu tells you how to fix it.

## The menu

Click the hand icon in the menu bar: an On/Off switch, **Show Camera**, **Gestures**, **Practice**,
**Teach Wave…**, **Send feedback…**, **Check for Updates…**, **Settings…**, **Quit**. Icon: slashed hand = off,
filled hand = on (orange = something needs attention).

## Privacy

Everything happens on your Mac. Video is processed live by Apple's Vision framework, never saved
and never sent anywhere. The only network use is opt-in: **Check for Updates…** (and a daily
background check you're asked to allow during setup) talks to a signed update feed over Sparkle,
and **Send feedback…** opens a local mail draft (app, version, macOS, and Mac model only) addressed
to the developer — nothing is collected or sent automatically.

## Troubleshooting

- **Nothing happens when I make a pose:** check the menu's status line, and turn on **Show Camera**
  to see what Wave sees. The label under the video shows the pose it recognizes. Face a light source
  and keep your hand about 1 to 5 feet from the camera, fully in view.
- **"Needs permission to press keys":** System Settings → Privacy & Security → Accessibility →
  switch Wave on.
- **"Camera is blocked":** System Settings → Privacy & Security → Camera → switch Wave on.
- **Permissions after an update:** builds are signed with a fixed requirement, so macOS should keep
  Camera and Accessibility across updates. If it asks again, remove Wave from both lists and re-add it.
- **Scroll goes the wrong way:** Settings → **Reverse scroll direction**.
- **⌃⌥W doesn't work:** another app may use that shortcut; Settings will say so.

## Can't find Wave?

On a MacBook with a notch the ✋ can hide behind it when the menu bar is crowded. Open Wave from
Spotlight (or Finder / Launchpad) any time: a small "Wave is running" window appears with the
on/off switch, Gestures, Practice and Settings. Wave also flashes "✋ Wave is on" each time it starts,
and shows setup again if a permission went missing.

## Tuning tools

- **Sensitivity** (Settings): wide Relaxed to Snappy range scaling how long each pose is held; the
  default is the forgiving (Snappy) end.
- **Record** (Practice): saves the hand's 21 landmark points (never video or images) plus the pose you
  were trying to `~/Library/Application Support/Wave/recordings/<time>-<gesture>.json`. Drop a file in
  `Tests/WaveCoreTests/Recordings/` and `swift test` replays it through the engine
  (`LandmarkRecording.replay`).
- **Timing readout**: open Settings while holding the Option key, turn on "Show timing". The label shows
  frame-to-action milliseconds and `~/Library/Logs/Wave.log` records each action.

## Build it yourself

```
swift test        # pose engine tests (no camera needed)
./build.sh        # builds dist/Wave.app (stable signature) and dist/Wave.dmg
./install.sh      # build and install to /Applications

# Optional, once, on a Mac with a screen: trust the local signing certificate so builds are
# signed with the real "Wave Dev" identity instead of the fixed-requirement fallback.
./Scripts/trust-signing.sh
```

SwiftPM fetches the pinned Sparkle dependency (for Check for Updates…) on first build; this needs
network once, then builds offline from the local package cache.

Layout: `Sources/WaveCore` is the pure pose brain (no AppKit/Vision, fully tested);
`Sources/Wave` is the app (camera, Vision, key / scroll injection, UI).

## License

MIT. See `LICENSE`. Copyright (c) 2026 Mark Kasdorf.
