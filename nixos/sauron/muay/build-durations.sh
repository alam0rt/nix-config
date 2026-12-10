#!/usr/bin/env bash
# Writes durations.json ({"<filename>": seconds}) for muay.iced.cool, so the
# page can show and sort by real lengths: only some yt-dlp titles carry a
# "(80 min)". Run on sauron after a library sync; it is optional — without it
# the page falls back to title durations and to what each browser has played.
#
#   ./build-durations.sh [library dir] [output file]
#
# Reuses the previous file's entries, so only new downloads get ffprobed.
# Plain bash + ffprobe: sauron has neither jq nor python3.
set -euo pipefail

LIB=${1:-/srv/share/public/muay_thai_library}
OUT=${2:-/srv/share/public/www/muay/durations.json}

declare -A old=()
if [[ -f $OUT ]]; then
  # one '"name": secs,' entry per line, as written below
  while IFS= read -r line; do
    [[ $line =~ ^\ *\"(.*)\":\ ([0-9.]+),?$ ]] && old[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
  done <"$OUT"
fi

json_str() { local s=${1//\\/\\\\}; printf '%s' "${s//\"/\\\"}"; }

tmp=$(mktemp "$OUT.XXXXXX")
trap 'rm -f "$tmp"' EXIT
new=0
{
  echo "{"
  first=1
  shopt -s nullglob
  for f in "$LIB"/*.{mp4,m4v,webm,mkv,mp3,m4a,opus}; do
    name=${f##*/}
    [[ $name =~ \.f[0-9]+\.[a-z0-9]+$ ]] && continue # unmerged yt-dlp format leftovers
    key=$(json_str "$name")
    secs=${old[$key]:-}
    if [[ -z $secs ]]; then
      secs=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f" 2>/dev/null || true)
      [[ $secs =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "skip (no duration): $name" >&2; continue; }
      secs=${secs%.*}
      new=$((new + 1))
    fi
    ((first)) || echo ","
    first=0
    printf '  "%s": %s' "$key" "$secs"
  done
  printf '\n}\n'
} >"$tmp"
chmod 644 "$tmp"
mv "$tmp" "$OUT"
trap - EXIT
echo "wrote $OUT ($new newly probed)" >&2
