#!/usr/bin/env bash
# Build the gogglebox schedule: probe every clip in the given intros subfolders,
# keep the ones a browser can play (H.264/VP8/VP9/AV1 video, AAC/MP3/Opus/Vorbis
# audio, in .mp4/.m4v/.webm), shuffle once, and write gogglebox.json, which
# nginx serves as /schedule.json.
#
#   ./build-schedule.sh                       # classic_tv only
#   ./build-schedule.sh classic_tv trailers   # several folders, mixed together
#   ./build-schedule.sh .                     # "." = the loose files in intros/
#
# Probe results are cached in .work/gogglebox-probe.tsv, so only new files are
# probed on later runs. Clips longer than MAX_SECS (default 300) are left out —
# some archive.org "trailer" items are whole films. Viewers pick up a new
# schedule within 30 minutes.
set -euo pipefail
INTROS=${INTROS:-/srv/share/public/intros}
MAX_SECS=${MAX_SECS:-300}
cd "$INTROS"
[ $# -gt 0 ] || set -- classic_tv
mkdir -p .work
cache=.work/gogglebox-probe.tsv # path<TAB>ok|bad<TAB>seconds
touch "$cache"

probe() { # one file -> one cache line
  local f=$1 out v a d
  out=$(ffprobe -v error -show_entries format=duration:stream=codec_name,codec_type \
    -of compact=p=0:nk=1 "$f" 2>/dev/null) || {
    printf '%s\tbad\t0\n' "$f"
    return
  }
  v=$(awk -F'|' '$2=="video"{print $1; exit}' <<<"$out")
  a=$(awk -F'|' '$2=="audio"{print $1; exit}' <<<"$out")
  d=$(awk -F'|' 'NF==1 && $1+0>0{print $1; exit}' <<<"$out")
  if [[ $v =~ ^(h264|vp8|vp9|av1)$ && (-z $a || $a =~ ^(aac|mp3|opus|vorbis)$) && -n $d ]]; then
    printf '%s\tok\t%s\n' "$f" "$d"
  else
    printf '%s\tbad\t%s\n' "$f" "${d:-0}"
  fi
}
export -f probe

list() {
  for dir in "$@"; do
    if [ "$dir" = . ]; then find . -maxdepth 1 -type f; else find "./$dir" -type f; fi
  done | sed 's|^\./||' | grep -E '\.(mp4|m4v|webm)$' | grep -vE '(^|/)\.' || true
}

files=$(list "$@")
[ -n "$files" ] || {
  echo "no clips found in: $*" >&2
  exit 1
}

new=$(grep -vxFf <(cut -f1 "$cache") <<<"$files" || true)
if [ -n "$new" ]; then
  echo "probing $(wc -l <<<"$new") new clips..." >&2
  tr '\n' '\0' <<<"$new" | xargs -0 -n1 -P8 bash -c 'probe "$0"' >>"$cache"
fi

tmp=$(mktemp gogglebox.json.XXXXXX)
awk -F'\t' -v max="$MAX_SECS" 'NR==FNR{want[$0]=1; next} ($1 in want) && $2=="ok" && $3<=max+0 && !seen[$1]++' \
  <(printf '%s\n' "$files") "$cache" | shuf |
  awk -F'\t' -v epoch="$(date +%s)" '
    { gsub(/\\/,"\\\\",$1); gsub(/"/,"\\\"",$1)
      items = items (n++ ? ",\n" : "") sprintf("  [\"%s\", %.3f]", $1, $3); total += $3 }
    END { if (!n) exit 1
          printf "{\"epoch\": %d, \"items\": [\n%s\n]}\n", epoch, items
          printf "%d clips, %.1f hours per loop\n", n, total/3600 > "/dev/stderr" }' >"$tmp"
chmod 644 "$tmp"
mv "$tmp" gogglebox.json
bad=$(awk -F'\t' 'NR==FNR{want[$0]=1; next} ($1 in want) && $2=="bad"' <(printf '%s\n' "$files") "$cache" | wc -l)
[ "$bad" -eq 0 ] || echo "skipped $bad clips a browser can't play (see $cache)" >&2
