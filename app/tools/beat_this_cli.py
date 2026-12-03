#!/usr/bin/env python3
"""beat_this (CPJKU, MIT) sidecar: prints {"beats": [...], "downbeats": [...]} for an audio file."""
import json
import sys

from beat_this.inference import File2Beats

beats, downbeats = File2Beats(checkpoint_path='final0', device='cpu', dbn=False)(sys.argv[1])
print(json.dumps({"beats": [round(float(b), 3) for b in beats], "downbeats": [round(float(b), 3) for b in downbeats]}))
