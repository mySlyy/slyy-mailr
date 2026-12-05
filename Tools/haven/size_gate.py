#!/usr/bin/env python3
"""Hub spec 003 step 2: Mailr's Haven client is at most LIMIT bytes compiled (80 KB agreed for Mailr; spec 003 says 50 KB) (release, arm64): code and data
(__TEXT + __DATA) of its object files. Usage: size_gate.py OBJ_DIR LIMIT"""
import pathlib, subprocess, sys

CLIENT = ["HavenClient.swift.o", "JSONValue.swift.o"]   # the client: transport, wire types, JSON
REPORT = ["MailAssistant.swift.o"]                        # Mailr's assistant on top of it (not gated)
obj, limit = pathlib.Path(sys.argv[1]), int(sys.argv[2])

def size(name):
    out = subprocess.run(["size", str(obj / name)], capture_output=True, text=True, check=True).stdout.split("\n")
    head, row = out[0].split(), out[1].split()
    keep = {"__TEXT", "__DATA", "__OBJC", "text", "data"}
    return sum(int(v) for h, v in zip(head, row) if h in keep)

total = 0
for n in CLIENT:
    total += size(n)
    print(f"{n:28} {size(n):>8}")
if sys.platform == "darwin":  # sections, for the record
    for n in CLIENT: print(subprocess.run(["size", "-m", str(obj / n)], capture_output=True, text=True).stdout)
for n in REPORT: print(f"{n:28} {size(n):>8}  (not gated)")
print(f"{'Haven client':28} {total:>8} / {limit}")
if total > limit:
    print(f"::error::Haven client is {total} bytes compiled, over the {limit} byte limit (hub spec 003)")
    sys.exit(1)
