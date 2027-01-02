#!/usr/bin/env python3
"""Check native API paths against a fresh CRM checkout before shipping an iOS build."""
from pathlib import Path
import re
import sys

if len(sys.argv) != 2:
    raise SystemExit("Usage: python3 NativeTests/check-crm-routes.py /path/to/irrigationcrm")
native = Path(__file__).resolve().parents[1] / "StormCRM"
app = Path(sys.argv[1]).resolve() / "src/app"
routes = [re.compile("^" + re.sub(r"\[[^/]+?\]", r"[^/]+", "/" + p.parent.relative_to(app).as_posix()) + "$") for p in (app / "api").rglob("route.ts")]
if not routes:
    raise SystemExit("No CRM routes found; provide the CRM repository root")
paths = set()
for source in native.rglob("*.swift"):
    for raw in re.findall(r'"(/api/[^"\n]+)"', source.read_text()):
        path = re.sub(r"\\\([^)]*\)", "placeholder", raw).split("?")[0]
        if not path.endswith("/"):
            paths.add(path)
missing = sorted(path for path in paths if not any(route.fullmatch(path) for route in routes))
if missing:
    raise SystemExit("Missing CRM routes:\n" + "\n".join(missing))
print(f"PASS: {len(paths)} native API paths have current CRM routes")

# Also catch supported paths called with a removed HTTP method (e.g. POST vs GET).
lookup = dict(re.findall(r'static (?:let|func) (\w+)[^\n]*?"(/api/[^"\n]+)"', (native / "Core/Networking/APIPath.swift").read_text()))
method_routes = []
for source in (app / "api").rglob("route.ts"):
    path = "/" + source.parent.relative_to(app).as_posix()
    pattern = re.compile("^" + re.sub(r"\[[^/]+?\]", r"[^/]+", path) + "$")
    methods = re.findall(r"export (?:async )?function (GET|POST|PUT|PATCH|DELETE)\b", source.read_text())
    method_routes.append((pattern, methods))
contracts = set()
for source in native.rglob("*.swift"):
    calls = re.findall(r'\.(get|reference|post|patch|put|delete|uploadImages|uploadMultipart|getData|postRawJSON)\(\s*path:\s*(?:APIPath\.(\w+)|"(/api/[^"\n]+)")', source.read_text())
    for method, name, raw in calls:
        path = lookup.get(name, raw)
        if not path: continue
        path = re.sub(r"\\\([^)]*\)", "placeholder", path).split("?")[0]
        method = {"reference": "GET", "getData": "GET", "postRawJSON": "POST", "uploadImages": "POST", "uploadMultipart": "POST"}.get(method, method.upper())
        contracts.add((method, path))
missing_methods = sorted((method, path) for method, path in contracts if not any(pattern.fullmatch(path) and method in methods for pattern, methods in method_routes))
if missing_methods:
    raise SystemExit("Missing CRM methods: " + str(missing_methods))
print(f"PASS: {len(contracts)} directly resolved native HTTP method/path contracts")
