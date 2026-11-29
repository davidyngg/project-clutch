"""Tracker frames (.jsonl) -> packets via the real python/udp_sender.PacketBuilder."""
import json, sys, time
sys.path.insert(0, sys.argv[1])
import importlib
import udp_sender
src, out = sys.argv[2], sys.argv[3]
import os
if os.environ.get("NOFILTER"):
    udp_sender.OneEuroFilter.__call__ = lambda self, v, t: v
for kv in os.environ.get("SET", "").split():
    mod, rest = kv.split(":"); k, v = rest.split("=")
    setattr(importlib.import_module(mod), k, float(v))
b = udp_sender.PacketBuilder("overhead")
if os.environ.get("FILTER"):
    mc, beta = map(float, os.environ["FILTER"].split(","))
    for flt in b.filters.values():
        flt.local.min_cutoff, flt.local.beta = mc, beta
t0 = time.time(); n = 0
with open(src) as f, open(out, "w") as o:
    for line in f:
        r = json.loads(line)
        pk = b.process(r); n += 1
        o.write(json.dumps({"frame_idx": r["frame_idx"], "timestamp_ms": r["timestamp_ms"], "hands": pk}) + "\n")
print(f"packets: {(time.time()-t0)/n*1000:.1f} ms per frame", file=sys.stderr)
