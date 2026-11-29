# Hand tracking

MediaPipe Tasks Hand Landmarker with OpenCV camera capture. Detects up to two
hands and exports all 21 named landmarks per hand. Everything runs locally
after dependencies and the model have been downloaded.

## Setup

From the project root, using Python 3.11 (the version tested on this machine):

```sh
python3.11 -m venv tracking/.venv
tracking/.venv/bin/python -m pip install -r tracking/requirements.txt
tracking/.venv/bin/python tracking/download_model.py
```

On Windows, use `py -3.11` to create the environment and
`tracking\.venv\Scripts\python.exe` for the remaining commands.
The model downloader validates the bundle before saving it and reuses an
existing model. Remove the model file and rerun the downloader if it is damaged.
The environment and downloaded model are excluded from Git. `.gdignore` keeps
Godot from importing this Python tools folder.

## Run

```sh
tracking/.venv/bin/python tracking/hand_tracking.py
```

The preview shows the skeleton and landmark indices, with a live coordinate
table for all 21 landmarks of each detected hand beside the camera image.
Press **C** to cycle between normalized XYZ, pixel XY, and world XYZ in meters.
Use `--coordinates pixel` or `--coordinates world_meters` to select the initial
table units. These choices affect the display; JSON always contains all units.
Each processed frame is printed as one JSON line.
Press **Q**, **Escape**, or **Ctrl+C** to stop.

## Calibrate wrist depth

MediaPipe's normalized Z uses the wrist as its origin, so wrist Z stays near
zero even when the whole hand moves toward the camera. Its `world_meters`
coordinates are also centered on the hand. Subtracting an initial wrist Z
does not recover whole-hand movement.

The preview includes a separate **Wrist Z (estimated)** readout:

1. Click **Calibrate** or press **K** while the preview window has focus.
2. During the three-second countdown, place your hand in its baseline pose
   (for example, spread flat on a table with the palm clearly visible).
3. Hold still until **Baseline set** appears. The tracker captures 15
   consecutive valid frames with stable apparent palm size.
4. Move toward or away from the camera while keeping a similar palm angle.
   Negative values mean toward the camera; positive values mean away.
   **Reset** or **R** clears the baseline and any pending capture.

The value is an approximate percentage of the baseline camera-to-hand
distance: `-20%` means an estimated distance of 80% of the baseline distance.
It is not centimeters or height above the table. The original coordinate
table continues to show MediaPipe coordinates, including near-zero wrist Z.

The estimate uses the ratio of baseline to current apparent palm size,
measured from the wrist and the four finger-base joints. Finger tips are
excluded so opening and closing fingers does not directly change the scale.
This assumes an unchanged camera, zoom, and palm pose. Tilting the hand,
occlusion, perspective, or detector noise can appear as depth movement;
calibration cannot remove these ambiguities from one RGB camera.

Left and right hands have separate baselines, retained for the current run.
You can calibrate them together or one at a time. Baselines are associated
with predicted handedness, not a persistent person ID; recalibrate when
changing people or camera setup. Ambiguous labels, low label confidence,
palms outside the frame, and very small palms show unavailable depth rather
than zero. Image-size or mirror changes clear the baselines automatically.

To start calibration automatically, including without a preview:

```sh
tracking/.venv/bin/python tracking/hand_tracking.py --calibrate
tracking/.venv/bin/python tracking/hand_tracking.py --calibrate --no-preview
```

Calibration requires a live camera; it is disabled for `--image`.

## Drive the Godot hands

`python/udp_sender.py` runs this tracker and streams each detected hand to
`scripts/udp_receiver.gd` over UDP (127.0.0.1:5005), which moves, rotates and
poses the matching MANO hand in `testscene.tscn`. Start the scene in Godot,
then from the project root:

```sh
tracking/.venv/bin/python python/udp_sender.py --calibrate
```

The scene is a first-person view of the hands. By default the camera is
expected overhead, looking down at the desk with you at the top of the image
(macOS Desk View, or a camera above the screen). For a webcam that faces you,
add `--view front`.

How the hands are posed:

- The palm's rotation comes straight from MediaPipe's own 3D hand (its
  image x and y plus its image depth), as the original version did. That
  keeps wrist turns and curls steady. When MediaPipe briefly mistakes your
  hand for the other one, its depth is unreliable, so for those frames the
  palm is followed in the image from where it was.
- Once your palm shape is known (see below), the image then fine-tunes that
  rotation: the palm is turned by up to 15 degrees so your palm's shape
  lines up with the image landmarks, changing by at most 3 degrees per frame
  so it can't snap. `--palm-refine 0` turns this off (MediaPipe's rotation
  as is); `--palm-refine 10` allows at most 10 degrees.
- The fingers and thumb are then fitted by `python/hand_fit.py`: a jointed
  hand (knuckles that bend and spread; middle and end joints that are
  hinges; a thumb that curls in one plane; real joint ranges) placed onto
  MediaPipe's image landmarks, which are accurate in x and y. MediaPipe's
  depth guides each finger toward or away from the camera. Fingers can no
  longer kink sideways or bend backward the way MediaPipe's raw 3D points
  sometimes do. Each finger is also kept close to its last frame's angles
  inside the fit, so the fingers are smoothed where the camera evidence is
  weighed, rather than only by the filter afterward. Where the thumb tip
  meets a fingertip in the image, the two are pulled together.
- `--fit direct` sends MediaPipe's raw 3D hand instead (the original
  version's points), and `--fit model` the older full model fit, for
  comparison.
- The output is smoothed with three One Euro filters: finger joints relative
  to the palm, the palm's rotation, and the hand's position.
- Your hand's proportions are measured automatically whenever the hand lies
  flat, palm square to the camera (for example flat on the desk): the palm
  shape from those frames, each bone's length from the longest it has looked
  (a tilted bone only ever looks shorter). Pressing K (calibrate) in the
  tracker captures them at once, and also sets the tracker's baseline for
  raising the hand toward the camera. They are saved to
  `python/hand_profile.json` and loaded at the next start, so the hand has
  your proportions from the first frame; laying it flat or K still
  re-measures it. `--no-hand-profile` starts from the default hand instead
  (do this, or press K, when someone else uses the tracker). Replays leave
  the file alone unless you pass `--hand-profile FILE`.
- `models/hands/ManoHand.gd` turns each model's palm to match the tracked
  palm and aims every finger bone along its tracked segment, twisting each
  finger (at most 30 degrees) so it bends in the same plane as yours, within
  joint limits counted from a straight finger. Each finger's first two
  segments (and the thumb's) are stretched to your own proportions, which
  the sender measures, so the model's fingers bend where yours do and reach
  as far (turn `match_proportions` off on the hand nodes for MANO's own
  proportions). When your thumb touches a fingertip, the model's thumb is
  bent to meet the model's fingertip; turn `pinch_contact` off to see the
  raw aim.

To test without a camera, replay recorded frames at their original speed:

```sh
tracking/.venv/bin/python python/udp_sender.py --replay tools/test_movements.jsonl --loop
```

Record your own with `--record session.jsonl`, or make frames from a video
with `tools/extract_clip.py`.

`--view`, `--fit`, `--palm-refine`, `--hand-profile`, `--no-hand-profile`, `--camera`, `--host`, `--port`, `--replay`, `--loop`,
`--record` and `--verbose` belong to the sender; every other option (`--calibrate`,
`--mirror`, `--no-preview`, ...) is passed to `hand_tracking.py`. Press **L**
in Godot to cycle a debug overlay on each hand: the model's bones (orange)
against the tracked finger directions at the model's lengths (green), then
also the tracked hand at your own proportions (cyan). Press **O** in Godot to
recenter, making your current pose each hand's resting pose. If each model
follows your other hand, enable `swap_handedness` on the `UDPReceiver` node.
Turn off `limit_joints` on a hand node to see the raw tracking.

## Performance

The performance display reports:

- **Model:** elapsed time for the current MediaPipe detection call.
- **Capture + processing:** current frame time through capture, color conversion,
  inference, coordinate extraction, and depth estimation, before JSON output
  and preview rendering.
- **Previous full frame:** elapsed time for the last completed camera iteration,
  including JSON output, drawing, and display wait. Slow output consumers can
  increase this number.
- **FPS:** throughput over the last 30 completed camera iterations. It starts
  with the available frames and includes camera pacing and display overhead.

The first frame shows a warmup message for full-frame timing and FPS. Still
images show model and processing times; full-frame timing and FPS remain
unavailable because the preview waits for user input. Left/right label
confidence is shown for each hand; landmark alignment can be assessed visually
against the camera image. Quantitative coordinate accuracy requires comparison
with known reference positions.
On macOS, allow camera access for the application launching Python in
System Settings → Privacy & Security → Camera.

```sh
# Save coordinates to a new file (existing files are never overwritten).
tracking/.venv/bin/python tracking/hand_tracking.py --output tracking/coordinates.jsonl

# Mirror the input and its coordinates, or select another camera.
tracking/.venv/bin/python tracking/hand_tracking.py --mirror --camera 1

# Process a still image without opening a window.
tracking/.venv/bin/python tracking/hand_tracking.py --image /path/to/hand.jpg --no-preview

# Capture a limited number of frames without a preview.
tracking/.venv/bin/python tracking/hand_tracking.py --no-preview --max-frames 100
```

Use `--num-hands N` to change the detection limit and `--model PATH` to use a
different Hand Landmarker task bundle. Model paths default relative to the
script, so launching from another directory works too. Image preview waits
for a key press; camera preview updates continuously.

## Output and coordinate meaning

Each JSON line contains `timestamp_ms`, `image_width`, `image_height`,
`mirrored`, `timing`, `depth_calibration`, and `hands`. `timing.inference_ms` and
`timing.processing_ms` contain the current frame's model and capture/processing
times in milliseconds, including when `--no-preview` is used.
Timestamps are strictly increasing elapsed
milliseconds during camera capture. A frame without detections has
`"hands": []`, allowing consumers to clear the previous hand state.

Each hand contains `handedness`, `handedness_score`, and `landmarks`.
Each landmark contains its `index`, `name`, and three coordinate sets:

| Field | Meaning |
| --- | --- |
| `normalized` | x/y relative to image width/height; z is depth relative to the wrist, roughly on the x scale. Smaller z is closer to the camera. |
| `pixel` | Floating point x/y in the processed image: x × width and y × height. Origin is top left; y increases downward. |
| `world_meters` | Estimated x/y/z in meters, centered on the individual hand. These do not locate the hand in the room. |

During tracking, each hand also contains `calibrated_depth`:

| Field | Meaning |
| --- | --- |
| `status` | `uncalibrated`, `calibrated`, or `unavailable`. |
| `depth_ratio` | Baseline palm size / current palm size, estimating current camera distance / baseline camera distance. |
| `depth_change_ratio` | `depth_ratio - 1`; zero at baseline, negative toward camera, positive away. Multiply by 100 for the displayed percentage. |
| `baseline_timestamp_ms` | Timestamp when this hand's baseline was captured, or `null`. |
| `reason` | Explanation when depth is absent, otherwise `null`. |

Both ratios are `null` when uncalibrated or unavailable. The frame-level
`depth_calibration` object provides `state` (`uncalibrated`, `countdown`,
`collecting`, or `calibrated`), a display `message`, and `calibrated_hands`.
The scale is the root-mean-square of the ten pairwise pixel distances between
palm landmarks 0, 5, 9, 13, and 17. Calibration uses their median scale over
15 consecutive frames whose scale range is at most 8% of that median.

Landmark order: wrist (0), thumb (1–4), index finger (5–8), middle finger
(9–12), ring finger (13–16), pinky (17–20). The tips are 4, 8, 12, 16, and 20.
Pixel positions are not clamped; model predictions can extend beyond an edge.
Mirroring is off by default. `--mirror` flips the input before both inference
and preview, so coordinates and handedness refer to that transformed input.
Hand labels/scores are the model's predictions; list order is not a persistent
identity. `handedness_score` measures the left/right classification, not the
accuracy of every coordinate.

For Python consumers, `extract_coordinates(result, width, height, timestamp_ms)`
provides the raw coordinate dictionary. Reuse a `RelativeDepthCalibration`
instance and call `update(record)` on each frame to attach calibration data;
call `request(timestamp_ms)` or `reset()` to control the baseline.
Coordinate output is ready for a future
Godot bridge; it does not yet drive `ManoHand.gd`, which expects joint rotations
rather than landmark positions.

## WiLoR live tracking (experimental)

[WiLoR](https://github.com/rolpotamias/WiLoR) is an alternative to MediaPipe:
a YOLO hand detector plus a large ViT that fits a full 3D MANO hand to each
hand it finds. `python/wilor_sender.py` sends the same UDP packets as
`python/udp_sender.py`, so Godot needs no changes. With Godot running:

```sh
wilor/.venv/bin/python python/wilor_sender.py
```

It takes the same `--camera` (auto prefers the iPhone) and `--view`
(overhead/front) options as `udp_sender.py`, or `--video FILE` instead of a
camera. In the preview window K resets the depth baseline (hold your hands
at their resting height) and Q or Esc quits; `--no-preview` hides it.
The first start converts WiLoR's ViT for the Neural Engine (about a minute);
later starts take about 15 seconds. On an M4 Pro it tracks one hand at about
18 fps and two hands at about 10 fps (`--fast` is about 10% faster and
slightly less accurate).

Setup on a new machine (about 4.5 GB), from the project folder:

```sh
git clone https://github.com/rolpotamias/WiLoR.git wilor/WiLoR
python3.10 -m venv wilor/.venv   # or: uv venv -p 3.10 wilor/.venv
wilor/.venv/bin/pip install -r wilor/requirements.txt
curl -L -o wilor/WiLoR/pretrained_models/detector.pt https://huggingface.co/spaces/rolpotamias/WiLoR/resolve/main/pretrained_models/detector.pt
curl -L -o wilor/WiLoR/pretrained_models/wilor_final.ckpt https://huggingface.co/spaces/rolpotamias/WiLoR/resolve/main/pretrained_models/wilor_final.ckpt
cp tracking/MANO_RIGHT.pkl wilor/WiLoR/mano_data/
```

`MANO_RIGHT.pkl` comes from https://mano.is.tue.mpg.de (free sign-up).

Everything it needs lives in `wilor/` (not committed: the code, its 2.6 GB of
weights, a Python 3.10 environment and a copy of `MANO_RIGHT.pkl`).
WiLoR's code and weights are licensed CC BY-NC-ND 4.0 (non-commercial use
only), its hand detector uses Ultralytics (AGPL-3.0) and MANO has its own
non-commercial license, so none of it may be
committed or shipped with the project. To remove it, delete the `wilor/`
folder and `python/wilor_sender.py`.

## Verification

```sh
tracking/.venv/bin/python -m unittest discover -s tracking -v
tracking/.venv/bin/python -m pip check
```

Tests cover coordinate conversion, left/right association, empty detections,
relative depth direction, calibration lifecycle, invalid samples, preservation
of raw landmarks, and actual model inference on sequential blank frames.
The inference test is skipped if the model has not been downloaded.

Reference: [Google's Hand Landmarker Python guide](https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker/python).
