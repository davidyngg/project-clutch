---
sidebar_position: 2
---

# Hand Tracking

This guide covers the tracker itself: how to set up your camera, how to calibrate, how your hands are turned into a pose, and every tracker setting. To use the hands in your own scenes, see [Godot Plugin](godot-plugin.md).

## How tracking works

A tracker is a Python program that the plugin runs in the background. For every camera frame it:

1. **Finds your hands** and their 21 landmarks: the wrist plus four points along each finger and the thumb.
2. **Works out a 3D pose** for each hand: where the wrist is, which way the palm faces, and how each finger joint is bent.
3. **Smooths the result** so the hands don't jitter.
4. **Sends it to Godot** over UDP on your own computer (port 5005 by default).

Both trackers send exactly the same data, so a scene works with either. They differ in how they do steps 1 and 2.

| | MediaPipe | WiLoR |
| --- | --- | --- |
| How it works | Google's Hand Landmarker finds the landmarks, then the plugin fits a jointed hand to them | A hand detector finds each hand, then a large neural network fits a full 3D MANO hand to it |
| Start-up time | A few seconds | About 15 seconds, and about a minute the very first time |
| Speed | Fast and light | About 18 fps with one hand and 10 fps with two, on an M4 Pro Mac |
| Licence | Open source | Non-commercial use only |

## Set up your camera

### Camera position

In the dock, set **Camera view** to match where your camera is:

- **Overhead (camera looks down at the table)**: the camera is above the desk looking down at your hands, for example macOS Desk View or a camera mounted above the screen. This is the default.
- **Front (camera faces you)**: a normal webcam pointing at you.

With an overhead camera, the trackers expect your arms to come into the picture **from the top of the image**, with the camera across the table looking down toward you. If your camera is behind you, so your arms come in from the bottom, turn on **Rotate the camera image 180° (arms enter from the bottom)** in the dock. Leave it off otherwise, or the hands turn around. The view in Godot is first-person either way.

### Using an iPhone

On a Mac, an iPhone can be used as a Continuity Camera. With **Camera** set to **Auto (prefers the iPhone)**, the plugin picks it when it's available. If it doesn't appear, wake the iPhone and press **Refresh** in the dock.

### Tips for good tracking

- **Keep your whole hand in view**, including the wrist. Hands at the edge of the picture are tracked less reliably.
- **Use even lighting** and a plain background that contrasts with your skin.
- **Avoid covering one hand with the other.** A single camera can't see a hand that's hidden behind something.
- **Track one hand if you only need one.** Setting **Hands to track** to 1 is a little faster and the tracker can never mix up your hands.

## Calibrate

Calibration happens mostly on its own. It's worth knowing what's going on so you can redo it when something looks off.

### Your hand's proportions

The tracker measures your own palm shape and finger lengths, so the hand in Godot bends where yours does and reaches as far.

- It measures whenever your hand lies **flat, with the palm square to the camera**, for example spread flat on the desk under an overhead camera.
- Pressing **K** measures it straight away, and also sets the depth baseline (see below).
- Your measurements are saved in `runtime/hand_profile.json` and loaded at the next start, so the hand has your proportions from the first frame.

When **someone else** uses the tracker, press **K** with their hand flat, or turn off **Remember my hand's proportions** in the tracker settings.

### Depth

One camera can't measure distance directly. MediaPipe estimates how far your hand is from the camera by how big your palm looks, compared with a **baseline** you set:

1. Hold your hand in its resting pose, for example spread flat on the desk.
2. Press **K** in the game, or **Reset depth** in the dock.
3. Hold still for the 3-second countdown, until the baseline is set.

After that, moving your hand toward the camera moves it toward the camera in Godot as well. Keep your palm at a similar angle for the best results. Tilting the hand changes how big the palm looks, and the tracker can mistake that for moving closer or further away.

To calibrate as soon as the tracker starts, turn on **Calibrate depth at start** in the MediaPipe settings.

### Origin and sensitivity

- The **origin** is where each hand rests in the scene. It's set automatically the first time each hand is seen, and **O** sets it again. See [Origin](godot-plugin.md#origin).
- **Wrist movement sensitivity** and **Depth sensitivity** in the dock scale how far the hands move in Godot for a given real movement. Raise them if you have to move a lot to cover the scene.

## How MediaPipe hands are posed

MediaPipe's own 3D points are accurate side to side, but its depth is rough. Raw, its fingers sometimes bend backward or kink sideways. The plugin builds a cleaner hand from it in a few steps:

1. **Palm rotation** comes from MediaPipe's 3D hand, which keeps wrist turns steady. If MediaPipe briefly mistakes your hand for the other one, its depth is unreliable for those frames, so the palm follows the image from where it was instead.
2. **Palm refine.** Once your palm shape is known, the image fine-tunes that rotation by up to 15 degrees, at most 3 degrees per frame, so it can't snap.
3. **Finger fitting.** A jointed hand is fitted to the landmarks: knuckles that bend and spread, middle and end joints that only hinge, a thumb that curls in one plane, and real human joint ranges. MediaPipe's depth guides each finger toward or away from the camera. Fingers can't kink sideways or bend backward.
4. **Pinch contact.** Where your thumb tip meets a fingertip in the image, the two are pulled together, so pinches close properly.
5. **Smoothing.** Each finger stays close to its angles from the last frame, and the result is smoothed again with One Euro filters, which smooth more when you hold still and less when you move quickly.

The **Finger fitting** setting can switch this off for comparison: `direct` sends MediaPipe's raw points, and `model` fits the palm as well as the fingers to the image.

WiLoR doesn't need these steps, because its neural network outputs a complete 3D hand directly.

## Tracker settings

Press **Settings...** next to the tracker in the dock. Changes are saved per computer and apply the next time the tracker starts. **Reset to defaults** restores them.

### MediaPipe

| Setting | Default | What it does |
| --- | --- | --- |
| **Hands to track** | 2 | 1 is a little faster and never confuses your hands. |
| **Finger fitting** | hybrid | `hybrid`: MediaPipe's palm with fitted fingers. `direct`: MediaPipe's raw points. `model`: palm and fingers both fitted to the image. |
| **Palm refine (degrees)** | 15 | How far the image may fine-tune MediaPipe's palm rotation. 0 turns it off. |
| **Mirror the camera image** | off | Flips the image before tracking, for a camera that mirrors. |
| **Remember my hand's proportions** | on | Saves your measured hand and loads it at the next start. |
| **Calibrate depth at start** | off | Starts the 3-second depth calibration as soon as the tracker starts. |
| **Log hand positions** | off | Prints each hand's position to the output, for debugging. |

### WiLoR

| Setting | Default | What it does |
| --- | --- | --- |
| **Hands to track** | 2 | 1 is much faster. |
| **Which hand** | any | Track only your left or right hand. |
| **Fast mode** | off | Skips five of the model's 32 blocks: about 10% faster, slightly less accurate. The first start after changing it converts the model again, which takes about a minute. |
| **Use the Neural Engine (Core ML)** | on | Runs the model on the Mac's Neural Engine, about 1.5 times faster than the GPU. macOS only. |
| **Full precision** | off | 32-bit instead of 16-bit maths: slower, rarely more accurate. |
| **Device for the rest** | auto | Where the parts outside the Neural Engine run: `auto`, `mps` (GPU) or `cpu`. |
| **Detect hands every N frames** | 3 | Higher is faster, but notices new or lost hands later. |
| **Detector image size** | 640 | Smaller is faster, but misses small or distant hands. |

## The preview window

With **Show the camera preview window** ticked in the dock, the tracker opens a window showing the camera image with each hand's tracked joints drawn on top. It's the quickest way to check whether a problem comes from the tracking or from your scene.

| Key | MediaPipe | WiLoR |
| --- | --- | --- |
| **K** | Start the depth calibration and measure your hand | Reset the depth baseline |
| **R** | Clear the depth baseline | |
| **C** | Switch the coordinate table between units | |
| **Q** or **Esc** | Close the tracker | Close the tracker |

The preview window needs to be focused for these keys to work. In the game, the **K** and **O** keys of the [HandTracker node](godot-plugin.md#calibration) do the same calibration without switching windows.

## Limits of a single camera

- **Depth is an estimate.** It's worked out from how big your hand looks, so tilting your hand can look like moving it closer or further away.
- **Hidden fingers are guessed.** When fingers are behind the palm or the other hand, their pose is the tracker's best guess.
- **Left and right can be confused** for a frame or two, especially with two hands close together. MediaPipe's palm handling covers short mix-ups. Tracking one hand avoids them entirely.

## Run the tracker from a terminal

You don't need this for normal use. It's handy for testing the tracker without Godot, or for recording and replaying hand movements. Run these from the project's root folder:

```bash
# MediaPipe, sending hands to Godot (add --view front for a webcam facing you)
addons/hand_tracking/runtime/mediapipe-venv/bin/python addons/hand_tracking/python/udp_sender.py --calibrate

# Record what the tracker sees, then replay it later without a camera
addons/hand_tracking/runtime/mediapipe-venv/bin/python addons/hand_tracking/python/udp_sender.py --record session.jsonl
addons/hand_tracking/runtime/mediapipe-venv/bin/python addons/hand_tracking/python/udp_sender.py --replay session.jsonl --loop

# WiLoR
addons/hand_tracking/runtime/wilor-venv/bin/python addons/hand_tracking/python/wilor_sender.py
```

Each setting above has a matching option, for example `--num-hands 1`, `--fit direct` or `--palm-refine 0`. The full list is in `addons/hand_tracking/python/TRACKING.md`.

## What the tracker sends

Each frame is one UDP packet of JSON, sent to `127.0.0.1` on port 5005. Here is an example, shortened to 2 of the 21 points:

```json
{
  "hands": [
    {
      "handedness": "Right",
      "position": [0.12, -0.4, 0.05],
      "points": [[0, 0, 0], [0.31, 0.12, 0.08]]
    }
  ]
}
```

- `handedness` is the user's own left or right hand.
- `position` is the wrist, and `points` are the 21 joints relative to the wrist.
- All coordinates are from the user's point of view: x is right, y is up and z is forward.

The tracker listens for commands on the next port up (5006), which is how **K** in the game and **Reset depth** in the dock reach it. The `HandTracker` node handles all of this for you. See [What a hand contains](godot-plugin.md#what-a-hand-contains) for how to read the hands in GDScript.
