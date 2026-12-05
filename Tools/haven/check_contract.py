#!/usr/bin/env python3
"""Hub spec 003 conformance, static part: the method names and error codes Mailr's Haven client uses exist in
haven.schema.json (x-methods, x-notifications, x-server-requests, x-errors). Usage: check_contract.py SCHEMA SRC_DIR"""
import json, pathlib, re, sys

schema = json.load(open(sys.argv[1]))
src = "\n".join(p.read_text() for p in sorted(pathlib.Path(sys.argv[2]).glob("*.swift")))
errors = []

# Calls Mailr makes: the `Method` enum; must be app-callable methods.
block = re.search(r"enum Method \{(.*?)\n    \}", src, re.S).group(1)
calls = set(re.findall(r'"([a-z_]+/[a-z_]+)"', block))
for m in sorted(calls):
    spec = schema["x-methods"].get(m)
    if spec is None: errors.append(f"method {m}: not in x-methods")
    elif spec["caller"] == "haven": errors.append(f"method {m}: Haven-only (FORBIDDEN for apps)")

# Everything else that looks like a method name: what Haven sends Mailr.
inbound = set(re.findall(r'"([a-z_]+/[a-z_]+)"', src)) - calls
known = schema["x-notifications"].keys() | schema["x-server-requests"].keys()
errors += [f"{m}: not in x-notifications / x-server-requests" for m in sorted(inbound - known)]

# Error codes: `case camelName = -32xxx` in the `Code` enum, named as in x-errors (UPPER_SNAKE).
block = re.search(r"enum Code: Int \{(.*?)\n    \}", src, re.S).group(1)
alias = {"METHOD_NOT_FOUND": "METHOD_NOT_FOUND", "INTERNAL_ERROR": "INTERNAL"}
codes = re.findall(r"(\w+) = (-\d+)", block)
for name, value in codes:
    snake = re.sub(r"(?<!^)([A-Z])", r"_\1", name).upper()
    snake = alias.get(snake, snake)
    if schema["x-errors"].get(snake) != int(value):
        errors.append(f"code {name} = {value}: x-errors has {snake} = {schema['x-errors'].get(snake)}")

print(f"haven contract: {len(calls)} calls, {len(inbound)} inbound, {len(codes)} error codes checked")
for e in errors: print("::error::" + e)
sys.exit(1 if errors else 0)
