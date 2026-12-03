# Cooldown

A small Mac menu-bar companion for the **Dab Rite GO** infrared thermometer: a live temperature
readout, a desktop widget, and sound cues while your quartz cools, so you don't have to watch the
little screen.

<p align="center">
  <img src="docs/images/widget-cooling.png" width="286" alt="The desktop widget: 621°F, hot, dab temperature in about 21 seconds">
  <img src="docs/images/menu.png" width="330" alt="The menu-bar dropdown: the temperature, the countdown, the targets, and a chime toggle for each cue in three groups">
</p>

## What it does

- **Live temperature** in the menu bar <img src="docs/images/menubar.png" height="18" alt="menu-bar item"> and in a
  desktop widget: a big readout, a colour zone, a countdown to the next target and a three-minute graph.
  Drag the widget anywhere, or lock it in place.
- **Sound cues** on your Mac when it's time to dab, time to dunk, a reminder if the quartz is still
  sitting there, and a different sound depending on whether you took it off in time or left it to cool
  all the way down. Voice lines are included; pick any sound, add your own, and play them on more than one
  output at once (say, headphones *and* speakers).
- **Keeps the GO in step.** Its presets follow your targets, and its own beeps pause while the Mac is
  announcing, then come back on, so the two never play over each other and the GO beeps normally on its own.
- **Detail view.** Click the widget and it opens into a big live graph: numbered axes, where each cue fired,
  a dotted line for where the temperature is heading, your last full cooldown behind it for comparison, and
  the current reading, cooling rate and countdowns alongside. Hover to read
  any point, use ← → to look back through earlier dabs, and go full screen to read it from across the room.
- **History** of every cooldown: the curve, the peak and the time from dab to dunk.
- **All of it stays on your Mac.** No account, no analytics; the only network use is the optional meme pack.

<p align="center">
  <img src="docs/images/widget-dabnow.png" width="286" alt="The widget at 549°F showing DAB NOW">
</p>

<p align="center">
  <img src="docs/images/detail.png" width="760" alt="The detail view: a large cooldown graph with the dab cue marked, a projected path to the dunk temperature, the previous cooldown for comparison, and the current reading and cues alongside">
</p>

## Requirements

- macOS 14 (Sonoma) or later, with Bluetooth
- A Dab Rite GO (tested with model TD5322A, firmware V3.1.2)

## Install

1. Download or clone this repository.
2. Double-click **`Install.command`**. It builds the app with Apple's free Command Line Tools (and offers to
   install them if needed), copies it to `~/Applications` and starts it. Run it again to update.

Prefer the terminal? `scripts/build.sh --install` does the same.

The app is built on your own Mac and signed ad hoc, not notarized. If someone gives you a copy they built,
right-click it and choose **Open** the first time.

**No GO handy?** Try the demo, which plays a recorded cooldown with its own separate settings and history:

    ~/Applications/Cooldown.app/Contents/MacOS/Cooldown --demo

## Connecting

1. Close the IR Sync app on your phone. The GO talks to one device at a time.
2. Turn the GO on. If Cooldown doesn't show a temperature within a few seconds, put the GO in pairing mode:
   hold the left button for 5 seconds, or click it 5 times (blue blink, double beep).

Cooldown remembers the GO and reconnects whenever it can see it; if it doesn't after you turn the GO on, use
pairing mode again. The GO switches itself off after five minutes without a button press.

## How the cues work

| Cue | When |
|---|---|
| Ready | The quartz cools to your dab temperature (550 °F by default) |
| Dunk | It reaches your dunk temperature (250 °F) |
| Reminder | It's still in front of the GO at the reminder temperature (230 °F) |
| Taken off in time | You took the quartz away after the dunk cue: the reading jumps straight to LOW |
| Left too long | It cooled in place all the way to the GO's floor of about 203 °F, where it shows LOW |
| Moved out of view | Before the dunk cue, the reading fell faster than quartz can cool (or went to LOW while still hot): the GO lost sight of it. The other cues wait, the graph carries on as a dotted estimate with a `?`, and everything picks back up when the quartz is in view again |
| Back in view | The GO can see the quartz again after a "moved out of view" cue: a short confirmation, unless a cooling cue is due at that same moment |

<p align="center">
  <img src="docs/images/demo.gif" width="760" alt="A full cooldown: a click on the widget opens the detail view, the dab cue fires and the widget flashes green, the quartz is moved out of view and the reading becomes a grey estimate under an amber pill, the menu-bar dropdown opens, the middle of the cooldown plays at 16×, then the dunk cue fires and the quartz is taken off">
</p>

The widget responds to a click (open or fold away the detail view), a drag (move it, unless locked) and a
right-click (options). The detail view also opens from the menu-bar dropdown; Esc or ⌘W closes it.

Readings are smoothed over three samples, and each cue needs two readings in a row, so a stray reading
doesn't set one off. The countdown learns from your last smooth cooldown, falling back to a cooling model
until it has one.

On screen, the reading shows DAB NOW while it is within 20 °F of your dab temperature and DUNK NOW from your
dunk temperature down, never above it.

<p align="center">
  <img src="docs/images/settings-alerts.png" width="420" alt="Settings: targets and the sound for each cue">
  <img src="docs/images/settings-history.png" width="420" alt="History: a saved cooldown curve">
</p>

## Sounds

- **Included:** short voice lines ("Ready", "Go", "Hurry up", "Congratulations", "Time over"…) and interface
  sounds from [Kenney](https://kenney.nl) (CC0), plus tones generated in code.
- **Your own:** Settings → Alerts → **Add a Sound File…** takes any audio file. Sounds in `~/Library/Sounds`
  and the Mac's built-in alert sounds are listed too.
- **Meme pack (optional):** a button in Settings downloads a handful of well-known meme clips from
  [myinstants.com](https://www.myinstants.com) onto your Mac and makes them the cues. They belong to their
  creators and aren't part of this repository.
- Sounds can play on several outputs at once. Idle USB speakers often stay muted for the first half second,
  which swallows a short clip, so Cooldown wakes an idle output with a moment of silence first.

## The GO's buttons

From the official [Dab Rite GO user guide](https://dabrite.com/dab-rite-go-user-guide/):

| To | Do this |
|---|---|
| Power on / off | Hold left 1 s / 3 s |
| Pairing mode | Hold left 5 s (or click it 5 times) |
| Change preset | Press right (Low / Medium / High) |
| Guide light off / 50% / 100% | Triple-click right |
| Light alerts on/off | Triple-click left (top square) |
| Mute sounds | Hold right 3 s (bottom square) |
| Flip the screen | Hold both 3 s |

All of the GO's settings are also in Cooldown's **Device** tab.

## Under the hood

Swift and SwiftUI with AppKit and Core Bluetooth, no third-party dependencies; it builds with the Command
Line Tools alone (no Xcode needed). The GO's Bluetooth protocol is written up in
[docs/PROTOCOL.md](docs/PROTOCOL.md), and `tools/` has small Python scripts for poking at it.

- Settings, saved sessions and added sounds: `~/Library/Application Support/Cooldown`
- Log: `~/Library/Logs/Cooldown.log`
- Replay a recording through the alert logic: `Cooldown --replay Resources/demo-session.csv`

## License

MIT for the code (see [LICENSE](LICENSE)). Bundled sounds are CC0; see [CREDITS.md](CREDITS.md).

Cooldown is an independent project, not affiliated with or endorsed by Dab Rite. Product names are trademarks
of their owners.
