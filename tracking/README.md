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

The performance display reports:

- **Model:** elapsed time for the current MediaPipe detection call.
- **Capture + processing:** current frame time through capture, color conversion,
  inference, and coordinate extraction, before JSON output and preview rendering.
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
`mirrored`, `timing`, and `hands`. `timing.inference_ms` and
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

Landmark order: wrist (0), thumb (1–4), index finger (5–8), middle finger
(9–12), ring finger (13–16), pinky (17–20). The tips are 4, 8, 12, 16, and 20.
Pixel positions are not clamped; model predictions can extend beyond an edge.
Mirroring is off by default. `--mirror` flips the input before both inference
and preview, so coordinates and handedness refer to that transformed input.
Hand labels/scores are the model's predictions; list order is not a persistent
identity. `handedness_score` measures the left/right classification, not the
accuracy of every coordinate.

For Python consumers, `extract_coordinates(result, width, height, timestamp_ms)`
provides the same dictionary directly. Coordinate output is ready for a future
Godot bridge; it does not yet drive `ManoHand.gd`, which expects joint rotations
rather than landmark positions.

## Verification

```sh
tracking/.venv/bin/python -m unittest discover -s tracking -v
tracking/.venv/bin/python -m pip check
```

Tests cover coordinate conversion, left/right association, empty detections,
and actual model inference on sequential blank frames. The inference test is
skipped if the model has not been downloaded.

Reference: [Google's Hand Landmarker Python guide](https://ai.google.dev/edge/mediapipe/solutions/vision/hand_landmarker/python).
