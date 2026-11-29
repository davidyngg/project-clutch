# Hand tracking accuracy check

Measures how well the Godot hands reproduce a real recording. Nothing here
is tuned to one recording: the video is only the evaluation input.

```sh
eval/run.sh                       # tools/test_movements.jsonl, Godot without smoothing
eval/run.sh my_frames.jsonl live  # any recording, with Godot's smoothing (adds lag)
```

`run.sh` streams recorded tracker frames through the real sender
(`python/udp_sender.py`), plays the packets through the real
`scripts/udp_receiver.gd` and `models/hands/ManoHand.gd` in headless Godot
(`replay.gd`), exports the posed joints and scores them (`score.py`).
Set `GODOT` and `PY` if Godot or the Python venv live elsewhere.

**Ground truth is the camera image.** MediaPipe's 2D landmarks are accurate
in x and y. For each frame the Godot hand's bone directions are mapped back
into camera axes, chained from the wrist at the user's own bone lengths
(measured in the first, flat-hand frames of the clip) and projected into the
image:

| metric | meaning |
| --- | --- |
| joint_err | mean 2D joint error, % of palm length |
| finger_err | same, each finger chained from its own knuckle |
| tip_err / p90_tip | mean / 90th percentile fingertip error, % palm length |
| pck20 | % of joints within 20% of a palm length |
| dir_err | in-image bone direction error, degrees |
| palm_flip | % of frames showing the wrong side of the palm |
| jitter | Godot's frame-to-frame bone motion minus the video's (deg/frame) |
| hyperext | % of frames with a finger joint bent backward over 20 degrees |
| pose_ok | % of hand-labelled frames (flat / fist / peace) whose finger bends match |

Depth cannot be seen in one image, so `pose_ok` uses frame ranges of the
test video labelled by eye (`POSES` in `score.py`); edit them for another
recording or ignore the number.

`viz.py` overlays the Godot pose (red) on video frames with MediaPipe's
landmarks (green) plus a side view. `render.gd` renders the Godot meshes per
frame (needs a display: run without `--headless`).

## Results on tools/test_movements.jsonl (1211 frames)

| | old pipeline | new |
| --- | --- | --- |
| joint_err | 14.2% | 8.0% |
| tip_err | 17.8% | 9.4% |
| p90 tip | 26.3% | 14.7% |
| pck20 | 76.9% | 95.7% |
| dir_err | 10.3 deg | 7.0 deg |
| pose_ok | 67.7% | 99.7% |
| palm_flip / hyperext | 0% / 0% | 0% / 0.1% |

Part of the remaining error is fixed by the model: MANO's thumb base sits
at a fixed spot on the wrist (about 19 degrees off a typical tracked thumb
base) and its palm shape differs from the user's.
