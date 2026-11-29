#!/bin/bash
# End-to-end accuracy check on recorded tracker frames:
#   frames (.jsonl) -> python/udp_sender.py PacketBuilder -> headless Godot
#   (the real udp_receiver.gd + ManoHand.gd) -> eval/score.py against the video.
# Usage: eval/run.sh [frames.jsonl] [exact|live]
#   exact: no smoothing in Godot (pose accuracy); live: Godot's smoothing too.
# Env: GODOT (default: the bundled macOS app), PY (default: tracking/.venv).
set -e
cd "$(dirname "$0")/.."
FRAMES=${1:-tools/test_movements.jsonl}
MODE=${2:-exact}
GODOT=${GODOT:-tools/Godot.app/Contents/MacOS/Godot}
PY=$(cd "$(dirname "${PY:-tracking/.venv/bin/python}")" && pwd)/$(basename "${PY:-tracking/.venv/bin/python}")
OUT=eval/out
mkdir -p $OUT
$PY eval/make_packets.py python "$FRAMES" $OUT/packets.jsonl
"$GODOT" --headless --path . -s eval/replay.gd -- "$PWD/$OUT/packets.jsonl" "$PWD/$OUT/godot_$MODE.jsonl" $MODE >/dev/null
cd eval && "$PY" score.py "../$FRAMES" "out/godot_$MODE.jsonl" --dump "out/scores_$MODE.json" --per-bin 600
