---
sidebar_position: 1
slug: /
---

# Introduction

Project Clutch puts your real hands into a Godot game. A regular camera such as a webcam, or an iPhone used as a Continuity Camera, watches your hands. A tracker running on your computer turns each frame into a 3D hand pose, and two hand models in the scene follow along in real time. You need no gloves, controllers or VR headset.

The hand tracking is packaged as a standalone Godot plugin, **Hand Tracking**. You install and run it from inside the Godot editor, so you never have to open a terminal.

![Air Canvas: drawing in the air by pinching](/img/showcase/air_canvas.png)

## Overview

### What it does

- **Tracks up to two hands** from a single camera and works out which is left and which is right.
- **Poses a 3D hand model for each hand.** It moves the wrist and turns the palm, and bends every finger joint within the real range of a human hand.
- **Gives your scripts the hand data.** A `HandTracker` node exposes each hand's position and its 21 joints, plus signals for when a hand appears, updates or is lost.
- **Includes example scenes** that use the hands for something, described below.

### How it works

In short, the pipeline has three stages:

1. **Tracker (Python).** The plugin starts a Python tracker in the background. It reads the camera and finds the 21 hand landmarks in each frame. For MediaPipe it then fits a jointed hand onto them, so fingers can't bend backward or kink sideways. It smooths the result and measures your own hand proportions over time.
2. **UDP stream.** Each frame is sent to Godot as a small packet on your own computer (port 5005 by default). Commands such as "reset depth" go back to the tracker on the next port (5006).
3. **Godot.** The `HandTracker` node receives the packets, and the scene drives the two MANO hand models from them. Coordinates are from your point of view: x right, y up, z forward.

## Requirements

- **Godot 4.7.**
- **A camera.** Any webcam works. On a Mac, an iPhone can be used as a Continuity Camera, and the plugin picks it automatically when it is set to Auto.
- **Disk space for the tracker you choose:** about 500 MB for MediaPipe, or about 4.5 GB for WiLoR.
- **Internet on first install.** The plugin downloads Python and everything else it needs by itself.
- **Operating system:** tested on macOS with Apple Silicon. Windows support is in place but not tested throughly yet.

## Choosing a tracker

The plugin ships with two trackers. Both send the same data, so any scene works with either.

| | MediaPipe | WiLoR |
| --- | --- | --- |
| Best for | Getting started, everyday use | Highest accuracy |
| Download size | About 500 MB | About 4.5 GB |
| Speed | Fast and light | Significantly more heavy, only use if you have the compute |
| Extra setup | None | A free [MANO](https://mano.is.tue.mpg.de) hand model download (sign-up required) |
| Licence | Open source | Non-commercial use only |

Start with **MediaPipe**. Switch to WiLoR later if you need more precise hands.

## Project layout

### Python tracker

The trackers live inside the plugin in `addons/hand_tracking/python/`:

- `udp_sender.py` runs the MediaPipe tracker, and `wilor_sender.py` runs the WiLoR tracker.
- `hand_fit.py` holds the jointed hand model that the MediaPipe tracker fits to the landmarks.
- `setup_env.py` is what the **Install** button runs.

Installed files go in `addons/hand_tracking/runtime/`. These include the Python environments, model weights, your saved settings and your measured hand profile. That folder is created on each computer and is not committed.

### Godot plugin

- The **Hand Tracking dock** in the editor lets you install a tracker, pick the camera and camera view, start and stop tracking, and adjust movement and depth sensitivity.
- The **HandTracker node** can be added to any scene. It can start the tracker when the scene runs and hands you the tracked hands.
- An **in-game overlay** (F3) shows the tracker status and lets you change settings while the game runs.

The example scenes are in the main project:

- **Main scene** (`testscene.tscn`): both hands, following yours.
- **Air Canvas** (`scenes/air_canvas.tscn`): pinch your thumb and index finger to draw in the air. Press C to clear.
- **Build Lab** (`scenes/build_lab.tscn`): make a fist near the box to pick it up, and open your hand to let go.

## Next steps

- [Installation](installation.md): set up the plugin and a tracker on your computer.
- [Godot Plugin](guides/godot-plugin.md): use the `HandTracker` node in your own scenes.
