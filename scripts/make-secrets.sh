#!/usr/bin/env bash
# Writes Packages/VeszBuszShared/Sources/VeszBuszShared/Secrets.swift, which is
# not in git. Values come from the environment, then from a .env file.
# Usage: scripts/make-secrets.sh [path/to/.env] [path/to/GoogleService-Info.plist]
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - "${1:-.env}" "${2:-GoogleService-Info.plist}" <<'PY'
import os, pathlib, plistlib, sys

# An empty variable says nothing: the file may still have the key.
env = {name: value.strip() for name, value in os.environ.items() if value.strip()}
dotenv, plist = map(pathlib.Path, sys.argv[1:3])
if dotenv.is_file():
    for line in dotenv.read_text().splitlines():
        name, sep, value = line.partition("=")
        if sep and not name.lstrip().startswith("#"):
            env.setdefault(name.strip(), value.strip().strip("\"'"))
if plist.is_file():
    google = plistlib.loads(plist.read_bytes())
    env.setdefault("FIREBASE_API_KEY", google.get("API_KEY", ""))
    env.setdefault("GOOGLE_CLIENT_ID", google.get("CLIENT_ID", ""))

names = {
    "BKK_API_KEY": "bkkKey", "CONFIG_KEY": "clientKey",
    "FIREBASE_API_KEY": "firebaseKey", "GOOGLE_CLIENT_ID": "googleClientId",
}
missing = [name for name in names if not env.get(name)]
if "BKK_API_KEY" in missing:
    sys.exit("BKK_API_KEY is needed; get one at https://opendata.bkk.hu")
quote = lambda text: '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'
lines = [f"    static let {swift} = {quote(env.get(name, ''))}" for name, swift in names.items()]
target = pathlib.Path("Packages/VeszBuszShared/Sources/VeszBuszShared/Secrets.swift")
target.write_text("enum Secrets {\n" + "\n".join(lines) + "\n}\n")
print(f"{target} written" + (f"; without {', '.join(missing)}" if missing else ""))
PY
