# Hand Tracking plugin

Webcam hand tracking in Godot without a terminal. Two trackers are included:

- **MediaPipe**: light and quick to install (about 500 MB). Good default.
- **WiLoR**: a full 3D hand model per hand, more accurate, heavier (about
  4.5 GB, around 18 fps on an M-series Mac). Needs one file you download
  yourself (MANO, see below). Non-commercial licences only.

Both send the same data, so a scene works with either.

## Set up (once per computer)

1. Enable the plugin: **Project > Project Settings > Plugins > Hand Tracking**
   (already on in this project). The **Hand Tracking** dock appears on the right.
2. Pick a tracker in the dock and press **Install**. It fetches everything
   itself (including Python, through [uv](https://docs.astral.sh/uv/), which it
   downloads if you don't have it) into `addons/hand_tracking/runtime/`.
   Progress shows in the dock's output. You can cancel and press Install again
   later: finished steps are kept.
3. **WiLoR only:** the dock then asks for the MANO hand model:
   press **Open the MANO website**, sign up (free), open *Download* and get
   *Models & Code* (`mano_v1_2.zip`). Then press **Choose MANO file...** and
   pick that zip (or the `MANO_RIGHT.pkl` inside it). If the file is already
   in your Downloads folder, Install finds it by itself.
4. The first time a tracker starts, macOS asks whether **Godot** may use the
   camera. Allow it. If you said no, the dock shows a button that opens the
   camera privacy settings; allow Godot there, then quit and reopen Godot.

## Use it

**From the dock:** choose the camera (Auto prefers an iPhone used as a
Continuity Camera), the camera view (overhead or front), then **Start
tracking**. The tracker keeps running while you press Play as often as you
like, and stops with **Stop** or when you close the editor. This is the best
way with WiLoR, which takes about 15 seconds to load.

**Wrist movement sensitivity** (in the dock) multiplies how far the hands move
across the camera image, sideways and along the table, the same way.

**Depth sensitivity** (in the dock) multiplies how far the hands move toward
or away from the camera: 2x means half the real movement gives the same
movement in Godot. It applies right away, even while the game runs, and works
with both trackers. A HandTracker node can override it.

**Tracker settings:** the **Settings...** button next to the tracker opens a
page with every option of the selected tracker, for example how many hands
to track, which hand, WiLoR's fast mode, Neural Engine use and detector
size, or MediaPipe's finger fitting. They are saved per computer in
`runtime/settings.cfg` and apply the next time the tracker starts (from the
dock or a HandTracker node).

**From a scene:** add a **HandTracker** node (Add Node > HandTracker). When the
scene runs it starts the tracker picked in the dock, unless one is already
running, and stops it when the game closes. Its options:

| Option | What it does |
| --- | --- |
| Tracker | `From Dock` (default), `MediaPipe` or `WiLoR` |
| Camera | empty for the dock's camera, or `auto`, `iphone`, a camera name or index |
| Auto Start | start the tracker when the scene starts |
| Keep Running After Exit | leave it running for the next Play (stop it in the dock) |
| Port | UDP port, 0 for the dock's (5005) |
| Reset Depth Key | K by default: resets the depth baseline from the game, like K in the preview window (hold your hands at their resting height; with MediaPipe it starts the 3-second calibration) |
| Origin Key | O by default: where each hand is now becomes its resting spot in the scene (saved). Each hand also sets its origin by itself the first time it is seen (Auto Origin); the dock's **Forget origin** clears it |
| Overlay Key | shows an in-game status panel (F3 by default) |

In the running game, two buttons in the top-left corner open the **Status**
panel (also F3) and a **Settings** panel with origin calibration, wrist
movement and depth sensitivity, and a zoom that widens or narrows the camera's
view of the movement space. Changes there are saved and show up in the dock.

Read the hands in your scripts:

```gdscript
@onready var hands: HandTracker = $HandTracker

func _process(_delta):
    var right := hands.get_hand("Right")      # {} when not tracked
    if right:
        var wrist_offset: Array = right["position"]   # [right, up, forward]
        var joints := hands.get_points("Right")       # 21 Vector3, wrist first
```

or connect to its signals: `hand_updated(handedness, hand)`, `hand_lost(handedness)`,
`packet_received(hands)`, `tracker_started`, `tracker_stopped(exit_code)`.
Coordinates are from the user's point of view: x right, y up, z forward.
The 21 joints follow MediaPipe's order (wrist 0, thumb 1-4, index 5-8, middle
9-12, ring 13-16, pinky 17-20), relative to the wrist.

In this project `testscene.tscn` has a HandTracker, and `scripts/udp_receiver.gd`
takes its hands from it to drive the two MANO hand models.

## Copy it to another project

Copy the `addons/hand_tracking` folder, without `runtime/` (each computer
makes its own with Install), and enable the plugin. Add these lines to that
project's `.gitignore`:

```
addons/hand_tracking/runtime/*
!addons/hand_tracking/runtime/.gdignore
```

## What's where

- `python/`: the trackers (`udp_sender.py` for MediaPipe, `wilor_sender.py`),
  `launcher.py` (runs a tracker and stops it cleanly), `setup_env.py` (Install),
  tests and [TRACKING.md](python/TRACKING.md) with the tracker details.
- `runtime/` (not committed): Python environments, WiLoR code and weights, the
  MANO file, your saved hand proportions, dock settings, `tracker.log` (the
  latest tracker output) and `tracker.json` (the running tracker). **Open
  folder** in the dock opens it.

## Notes

- Stopping is clean: the tracker gets Ctrl+C so it saves your hand and frees
  the camera. If Godot crashes or is force-quit, the tracker notices and stops
  by itself.
- The trackers take commands on their port + 1 (5006 by default): this is how
  K in the game and the dock's **Reset depth** button reach them.
- Only one tracker runs at a time. The dock and the game see each other's
  tracker, and the dock can stop one the game started.
- Running from the editor is supported. An exported game needs the
  `HAND_TRACKING_HOME` environment variable pointing at an addon folder with
  an installed `runtime/`.
- Tested on macOS (Apple Silicon). The Windows paths are in place but untested.
