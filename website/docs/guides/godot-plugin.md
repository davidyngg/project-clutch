---
sidebar_position: 1
---

# Godot Plugin

The **Hand Tracking** plugin has three parts:

- **The Hand Tracking dock** in the editor, where you install a tracker, pick a camera, and start and stop tracking.
- **The `HandTracker` node**, which you add to a scene to receive the hands in your game.
- **An in-game overlay**, which shows the tracker's status and settings while the game runs.

This guide assumes the plugin and a tracker are already installed. If not, start with [Installation](../installation.md).

## The Hand Tracking dock

The dock sits on the right side of the editor. Its settings are saved per computer and shared with every `HandTracker` node.

| Control | What it does |
| --- | --- |
| **Tracker** | Picks MediaPipe or WiLoR. See [Choosing a tracker](../intro.md#choosing-a-tracker). |
| **Install** | Installs the selected tracker. Once installed, it reads **Reinstall / repair**. |
| **Settings...** | Opens every option of the selected tracker, such as how many hands to track. Changes apply the next time the tracker starts. |
| **Camera** | Which camera to use. **Auto (prefers the iPhone)** picks an iPhone used as a Continuity Camera when one is available. **Refresh** lists the cameras again. |
| **Camera view** | **Overhead (camera looks down at the table)** or **Front (camera faces you)**. Pick the one that matches where your camera is. |
| **Start tracking** / **Stop** | Starts or stops the tracker. It keeps running while you press Play as often as you like. |
| **Show the camera preview window** | Opens a window with the camera image and the tracked joints drawn on top. |
| **Wrist movement sensitivity** | Multiplies how far the hands move sideways and along the table. At 2x, half the real movement gives the same movement in the game. |
| **Depth sensitivity** | Multiplies how far the hands move toward or away from the camera. It applies right away, even while the game runs. |
| **Reset depth** | Makes the hands' current height the resting height. |
| **Forget origin** | Clears the saved resting spot of each hand. See [Origin](#origin). |
| **UDP port** | The port the tracker sends to. The default is 5005, and commands go to the next port, 5006. |
| **Open folder** | Opens `addons/hand_tracking/runtime/`, where `tracker.log` has the tracker's latest output. |

:::tip
Starting the tracker from the dock is the quickest way to work, especially with WiLoR, which takes about 15 seconds to load. The tracker stays running between Plays, so you only wait once.
:::

## Add hands to a scene

1. Open your scene and choose **Add Child Node**.
2. Search for **HandTracker** and add it.
3. Press **Play**.

When the scene starts, the node starts the tracker picked in the dock, unless one is already running, and stops it again when the game closes. If the dock already started the tracker, the node simply uses it and leaves it running.

The node only receives the hands. It doesn't draw anything. To see them, read the hand data in a script as shown below, or look at the playground project, which drives two 3D hand models from it.

## Read the hands in a script

### Get the latest hand

Call `get_hand()` or `get_points()` whenever you need the hands, for example in `_process`:

```gdscript
extends Node3D

@onready var hands: HandTracker = $HandTracker

func _process(_delta: float) -> void:
	var right := hands.get_hand("Right")   # {} when the right hand isn't tracked
	if right.is_empty():
		return

	var wrist: Array = right["position"]   # [right, up, forward]
	var joints := hands.get_points("Right")  # 21 Vector3s, wrist first
	print("Wrist at ", wrist, ", index fingertip at ", joints[8])
```

### Use signals

You can also connect to the node's signals instead of checking every frame:

```gdscript
func _ready() -> void:
	hands.hand_updated.connect(_on_hand_updated)
	hands.hand_lost.connect(_on_hand_lost)

func _on_hand_updated(handedness: String, hand: Dictionary) -> void:
	pass  # called for every new frame of each hand

func _on_hand_lost(handedness: String) -> void:
	print(handedness, " hand left the camera view")
```

| Signal | When it fires |
| --- | --- |
| `hand_updated(handedness, hand)` | Each time new data arrives for a hand. |
| `hand_lost(handedness)` | When a hand hasn't been seen for `hand_timeout` seconds. |
| `packet_received(hands)` | For every packet, with the list of all hands in it. |
| `tracker_started` | When the node starts the tracker. |
| `tracker_stopped(exit_code)` | When a tracker the node started exits. `0` means it stopped normally. |

### What a hand contains

Each hand is a `Dictionary`:

| Key | Value |
| --- | --- |
| `"handedness"` | `"Left"` or `"Right"`: the user's own left or right hand. |
| `"position"` | The wrist position as `[right, up, forward]`, relative to the hand's [origin](#origin), with the sensitivities applied. |
| `"points"` | 21 joints, each `[right, up, forward]`, relative to the wrist. |

All coordinates are from the user's point of view: **x is right, y is up and z is forward**. So the user's right hand moving right always means +x, whichever way the camera faces.

The joints are scaled so the palm, from the wrist to the middle finger's knuckle, is about 1 unit long. That makes distances between joints the same whether the hand is near or far from the camera. They follow MediaPipe's order:

| Joints | Part of the hand |
| --- | --- |
| 0 | Wrist |
| 1 to 4 | Thumb, from the base to the tip |
| 5 to 8 | Index finger, from the knuckle to the tip |
| 9 to 12 | Middle finger |
| 13 to 16 | Ring finger |
| 17 to 20 | Little finger |

### Example: detect a pinch

Because the joints are measured in palm lengths, a pinch is simply the thumb tip (4) close to the index fingertip (8):

```gdscript
const PINCH_DISTANCE := 0.3  # in palm lengths

func is_pinching(handedness: String) -> bool:
	var joints := hands.get_points(handedness)
	if joints.is_empty():
		return false
	return joints[4].distance_to(joints[8]) < PINCH_DISTANCE
```

The gap is usually about 0.1 to 0.25 while pinching and 0.6 or more with the hand open.

## HandTracker options

Select the node to change these in the Inspector.

| Option | Default | What it does |
| --- | --- | --- |
| **Tracker** | From Dock | `From Dock`, `MediaPipe` or `WiLoR`. |
| **Camera** | empty | Empty uses the dock's camera. Otherwise `auto`, `iphone`, a camera name or a camera number. |
| **Auto Start** | on | Starts the tracker when the scene starts, unless one is already running. |
| **Keep Running After Exit** | off | Leaves the tracker running after the game closes, so the next Play doesn't wait for it to load. Stop it from the dock. |
| **Port** | 0 | UDP port to listen on. `0` uses the dock's port. |
| **Depth Sensitivity** | 0 | Overrides the dock's depth sensitivity for this scene. `0` uses the dock's. |
| **Movement Sensitivity** | 0 | Overrides the dock's wrist movement sensitivity for this scene. `0` uses the dock's. |
| **Hand Timeout** | 0.5 | Seconds without data before a hand counts as lost. |
| **Reset Depth Key** | K | Resets the depth baseline from the game. Set to `None` to turn it off. |
| **Origin Key** | O | Makes where each hand is now its resting spot. Set to `None` to turn it off. |
| **Auto Origin** | on | Sets each hand's origin by itself the first time it's seen, if none is saved yet. |
| **Overlay Key** | F3 | Shows or hides the status overlay. |
| **Overlay Visible At Start** | off | Shows the status overlay as soon as the game starts. |

## HandTracker methods

| Method | What it does |
| --- | --- |
| `get_hand(handedness)` | The newest data for `"Left"` or `"Right"`, or `{}` if that hand isn't tracked now. |
| `get_points(handedness)` | The hand's 21 joints as a `PackedVector3Array`, or empty if it isn't tracked. |
| `is_hand_tracked(handedness)` | `true` while that hand is being seen. |
| `calibrate_origin()` | Same as the origin key: each hand's current spot becomes its resting spot. |
| `clear_origin()` | Forgets the saved origin. Each hand sets a new one when next seen. |
| `reset_depth()` | Same as the reset depth key. With MediaPipe this starts a 3-second calibration. |
| `start_tracker()` / `stop_tracker()` | Starts or stops the tracker yourself, for example with **Auto Start** off. `stop_tracker()` only stops a tracker this node started. |
| `is_running()` | `true` while any tracker is running, whoever started it. |
| `tracker_name()` | The tracker this node would start: `"mediapipe"` or `"wilor"`. |

The node also has `status` (for example `"running"` or `"error: camera not allowed"`) and `packets_per_second`, which are handy for your own status display.

## Calibration

### Origin

The **origin** is where each hand rests in the scene. A hand at its origin has a `position` of `[0, 0, 0]`.

- With **Auto Origin** on, each hand sets its origin by itself the first time it's seen.
- To set it again, hold your hands where they should rest and press **O** in the game, or call `calibrate_origin()`.
- The origin is saved, so it's kept for the next runs. **Forget origin** in the dock clears it.

### Depth

A single camera can't measure depth directly, so the tracker estimates it. MediaPipe, for example, uses how big your palm looks. To set the baseline, hold your hands at their resting height and press **K** in the game, or **Reset depth** in the dock. With MediaPipe this starts a 3-second calibration, so keep your hand still until it finishes.

## In-game overlay

Two buttons in the top-left corner of the running game open the overlay:

- **Status** (or **F3**): the tracker's state, the packet rate, which hands are seen, a top-down sketch of each hand, and the tracker's output.
- **Settings**: origin calibration, wrist movement and depth sensitivity, and a zoom that widens or narrows the camera's view of the space the hands move in. Changes are saved and show up in the dock as well.

## Changing scenes

When you change scenes with `change_scene_to_file()` or similar, the next scene's `HandTracker` takes over the running tracker instead of restarting it, as long as it appears within 3 seconds. If no new `HandTracker` appears, the tracker is stopped.

## Exported games

The plugin is built for running from the Godot editor. An exported game can use it too, but it needs the `HAND_TRACKING_HOME` environment variable pointing at an `addons/hand_tracking` folder that has an installed `runtime/`.

## Examples in the playground

The Plugin + Playground download includes working scripts you can copy from:

- `scripts/udp_receiver.gd` takes the hands from a `HandTracker` and drives the two 3D hand models in the main scene.
- `scripts/HandGesture.gd` works out how curled each finger is, whether the hand is a fist, and the pinch gap.
- `scenes/air_canvas.tscn` and `scenes/build_lab.tscn` use those gestures to draw in the air and to pick up a box.
