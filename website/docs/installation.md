---
sidebar_position: 2
---

# Installation

There are two ways to install Project Clutch. Pick the one that fits what you want to do:

| | Plugin only | Plugin + Playground |
| --- | --- | --- |
| What you get | The **Hand Tracking** plugin, added to your own Godot project | This whole Godot project: the plugin, already set up, plus the example scenes |
| Best for | Adding hand tracking to a game you're making | Trying hand tracking out, or learning from working examples |
| Example scenes | None | Main scene, Air Canvas and Build Lab |

Both paths end the same way. You install a tracker from inside Godot, and you won't need a terminal for that.

## Before you start

You need:

- **Godot 4.7**, from [godotengine.org](https://godotengine.org/download).
- **A camera.** A built-in or USB webcam works. On a Mac, an iPhone used as a [Continuity Camera](https://support.apple.com/en-us/102546) also works, and the plugin prefers it automatically.
- **Disk space:** about 500 MB for the MediaPipe tracker, or about 4.5 GB for WiLoR. See [Choosing a tracker](intro.md#choosing-a-tracker) if you're not sure which you want. Start with MediaPipe.
- **An internet connection** for the install. Afterwards, tracking runs entirely on your computer.

You don't need to install Python yourself. The plugin uses [uv](https://docs.astral.sh/uv/) to fetch the right Python version and packages, and downloads uv too if you don't have it.

:::note
The plugin is tested on macOS with Apple Silicon. Windows support is in place but hasn't been tested yet.
:::

## Option 1: Plugin only

Use this to add hand tracking to your own Godot 4.7 project.

1. Download [**`hand_tracking-plugin.zip`**](https://github.com/davidyngg/project-clutch/releases/latest/download/hand_tracking-plugin.zip) from the latest release. It's also on the [Download](/download) page.
2. Unzip it into your project's root folder, the one that contains `project.godot`. You should end up with `addons/hand_tracking/` inside your project.
3. Open your project in Godot and enable the plugin under **Project › Project Settings › Plugins › Hand Tracking**. The **Hand Tracking** dock appears on the right side of the editor.
4. If your project uses git, add these lines to its `.gitignore`. They keep the large downloaded files out of your repository:

```gitignore
addons/hand_tracking/runtime/*
!addons/hand_tracking/runtime/.gdignore
```

Then continue with [Install a tracker](#install-a-tracker).

## Option 2: Plugin + Playground

Use this to get the full Project Clutch project, with the plugin already enabled and the example scenes ready to run.

1. Get the project in one of two ways:
   - **Download:** get [**`project-clutch-playground.zip`**](https://github.com/davidyngg/project-clutch/releases/latest/download/project-clutch-playground.zip) from the latest release and unzip it.
   - **Clone with git:**
     ```bash
     git clone https://github.com/davidyngg/project-clutch.git
     ```
2. Start Godot, choose **Import**, and select the `project.godot` file in that folder.
3. Open the project. The **Hand Tracking** dock appears on the right side of the editor.

The playground includes these scenes. Switch between them with the **Scene** dropdown in the top right corner while the game runs:

- **Main scene** (`testscene.tscn`): both hands, following yours.
- **Air Canvas** (`scenes/air_canvas.tscn`): pinch your thumb and index finger to draw in the air. Press C to clear.
- **Build Lab** (`scenes/build_lab.tscn`): make a fist near the box to pick it up, and open your hand to let go.

## Install a tracker

This step is the same for both options. All of it happens in the **Hand Tracking** dock.

### MediaPipe

1. Set **Tracker** to **MediaPipe**.
2. Press **Install MediaPipe**.
3. Wait for **Install finished.** in the dock's **Output**. Keep the editor open while it runs.

The install sets up a Python 3.11 environment with the tracker's packages in `addons/hand_tracking/runtime/`. If you cancel or it fails, press Install again. Steps that already finished are kept, so it picks up where it left off.

### WiLoR (optional)

WiLoR is the larger, more accurate tracker. It also needs the **MANO hand model**, which you have to download yourself because of its licence.

1. Set **Tracker** to **WiLoR** and press **Install WiLoR**.
2. When the dock says WiLoR needs the MANO file, press **1. Open the MANO website**.
3. Sign up (it's free), open **Download**, and get **Models & Code** (`mano_v1_2.zip`).
4. Back in the dock, press **2. Choose MANO file...** and pick that zip, or the `MANO_RIGHT.pkl` file inside it.

If `mano_v1_2.zip` is already in your Downloads folder, the install finds it by itself and skips steps 2 to 4.

:::caution
WiLoR and the MANO model are licensed for non-commercial use only.
:::

## Check that it works

1. In the dock, choose your **Camera**. **Auto** is fine for most setups. Press **Refresh** if a camera you just plugged in is missing.
2. Choose the **Camera view**:
   - **Overhead (camera looks down at the table)**, for a camera above your desk, such as macOS Desk View.
   - **Front (camera faces you)**, for a normal webcam.
   - **Egocentric** i.e. a first person view.
3. Press **Start tracking**. With **Show the camera preview window** ticked, a window opens showing your hands with their tracked joints drawn on top. If you see that, tracking works.
4. Then:
   - **Plugin + Playground:** press **Play** in Godot. The two hand models in the main scene should follow your hands.
   - **Plugin only:** add a **HandTracker** node to a scene to receive the hands. [Godot Plugin](guides/godot-plugin.md) shows how.

The tracker keeps running between Plays. Press **Stop** in the dock when you're done, or simply close the editor.

If something doesn't work, the dock's **Open folder** button opens `runtime/`, where `tracker.log` has the latest tracker output. See [Troubleshooting](troubleshooting.md) as well.

## Reinstall or remove

- **Repair an install:** once a tracker is installed, its button reads **Reinstall / repair MediaPipe** (or WiLoR). Press it to fix a broken install.
- **Remove the downloaded files:** close Godot and delete `addons/hand_tracking/runtime/`. This removes the Python environments, model files, your saved settings, your measured hand profile, and uv if the plugin downloaded it. uv also keeps the Python versions and packages it downloaded in a cache in your home folder. If you have uv in a terminal, `uv cache clean` clears it.
- **Remove the plugin** (Plugin only): turn it off in **Project Settings › Plugins**, then delete `addons/hand_tracking/`.
