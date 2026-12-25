#!/usr/bin/env bash
# Uploads the deployed mod and release/images/shot-1.jpg to shot-5.jpg to the Steam Workshop, through the running debug build.
# Usage: workshop-upload.sh [CHANGE_NOTE]
#   CHANGE_NOTE   replaces last_changes of metadata.lua as the change note of this upload
# Deploy the mod and start the debug build with the ja3-play skill first.
set -euo pipefail
cd "$(dirname "$0")/.."
S="${JA3_PLAY:-$HOME/.claude/skills/ja3-play}/scripts"
version=$(sed -n "s/^\t'version', \([0-9]*\),.*/\1/p" mod/metadata.lua)

loaded=$("$S/lua.py" -e 'tostring(Mods["ImprovedInterruptSystem"].version)')
[ "$loaded" = "OK $version" ] || { echo "the game loaded '$loaded', but the repository has build $version" >&2; exit 1; }

source "$S/env.sh"
shots="$(dirname "$JA3_SETTINGS")/WorkshopShots"
trap 'rm -rf -- "$shots"' EXIT
mkdir -p "$shots"
cp release/images/shot-[1-5].jpg "$shots/"

note=nil
[ $# -eq 0 ] || note=$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1], ensure_ascii=False))' "$1")
printf 'iis_change_note = %s\nreturn "ok"\n' "$note" | "$S/lua.py" >/dev/null
"$S/lua.py" tools/workshop-upload.lua
"$S/wait.sh" -t 600 'iis_upload and iis_upload.done'
result=$("$S/lua.py" -e 'table.concat(iis_upload.messages, " || ")')
echo "$result"
[[ "$result" == *"was successfully uploaded"* ]]
