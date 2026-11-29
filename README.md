# project-capstone
Hand tracking: open the project in Godot and use the **Hand Tracking** dock
(Install, then Start tracking). See [addons/hand_tracking/README.md](addons/hand_tracking/README.md).

Scenes (switch with the **Scene** dropdown at the top right while running):
- `testscene.tscn` (main): both hands.
- `scenes/air_canvas.tscn`: pinch thumb and index finger to draw in the air, C clears.
- `scenes/build_lab.tscn`: make a fist near the box to pick it up, open your hand to let go.

Air Canvas and Build Lab are ported from Oswin's `oswin-development` branch.
Add a scene to `SCENES` in `scripts/scene_selector.gd` to make it switchable.
