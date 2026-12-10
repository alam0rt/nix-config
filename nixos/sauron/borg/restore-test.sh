#!/usr/bin/env bash
# Disaster-recovery drill: restore the media stack's state from the offsite
# borg repo on rsync.net and boot it in a throwaway sandbox, using nothing from
# sauron. Secrets come from this repo's master-encrypted .age files and a
# YubiKey, exactly as they would after losing the server. See docs/disaster-recovery.md.
#
#   restore-test.sh unlock            decrypt borg passphrase + ssh key (YubiKey touch)
#   restore-test.sh list [N]          show the newest N archives
#   restore-test.sh run [ARCHIVE]     extract + verify + boot (default: newest archive)
#   restore-test.sh lock              wipe decrypted secrets
#   restore-test.sh clean             wipe secrets and the work dir
#
# Env: WORK (default ~/restore-test); SERVICES (default: all four below).
#
# Safe against production: reads use --bypass-lock (no lock files written to
# the repo), the sandbox has no network, and everything lands in $WORK.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
flake_root=$(cd "$here/../../.." && pwd)
WORK=${WORK:-$HOME/restore-test}
SERVICES=${SERVICES:-jellyfin radarr sonarr prowlarr}
SECRETS=${XDG_RUNTIME_DIR:-/tmp}/borg-restore-test # tmpfs: never hits disk

# Caches the apps rebuild from the media or the internet. On 2026-12-11 they
# were 24 of the 26 GB of these four dirs (Jellyfin's extracted subtitles
# alone 17.8 GB), and rsync.net serves ~0.8 MB/s to Australia: 9 h with them,
# under 1 h without. After a total loss the media is gone too, so they're
# worthless. EXCLUDES= (empty) restores everything.
EXCLUDES=${EXCLUDES-srv/data/jellyfin/data/subtitles srv/data/jellyfin/data/attachments
srv/data/jellyfin/data/trickplay srv/data/jellyfin/data/introskipper
srv/data/radarr/MediaCover srv/data/sonarr/MediaCover}

# Which flake input each service's package comes from, as in
# ../media/default.nix. The version must match sauron's: all four migrate
# their DB forward on start and refuse one written by a newer release.
declare -A SRC=([jellyfin]=nixpkgs-unstable [prowlarr]=nixpkgs-unstable
  [radarr]=nixpkgs [sonarr]=nixpkgs)

export BORG_REPO=hk1068@hk1068.rsync.net:mordor/srv/data
export BORG_BASE_DIR=$WORK/borg-base # fresh cache/keys dir, like a new machine
export BORG_RELOCATED_REPO_ACCESS_IS_OK=yes
export BORG_PASSCOMMAND="cat $SECRETS/borg-pass"
export BORG_RSH="ssh -i $SECRETS/borg-ssh -o IdentitiesOnly=yes \
  -o StrictHostKeyChecking=accept-new -o ConnectTimeout=30 \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=6"
borg_args=(--remote-path=borg14 --bypass-lock)

log() { printf '\033[1m==> %s\033[0m\n' "$*" >&2; }
ok() { printf '  \033[32mok\033[0m   %s\n' "$*"; }
bad() {
  printf '  \033[31mFAIL\033[0m %s\n' "$*"
  failures=$((failures + 1))
}
warn() { printf '  \033[33mwarn\033[0m %s\n' "$*"; }
note() { printf '       %s\n' "$*"; }
failures=0

# The node a root input points at. Not .nodes[<input>]: root's "nixpkgs" is
# the lock node "nixpkgs_3"; the node named "nixpkgs" belongs to another input.
lockrev() {
  jq -r --arg i "$1" '.nodes[.nodes.root.inputs[$i]].locked.rev' "$flake_root/flake.lock"
}

nixbin() { # nixbin INPUT ATTR -> PATH entries for every output with a bin/
  local out
  for out in $(nix build --no-link --print-out-paths "github:NixOS/nixpkgs/$(lockrev "$1")#$2"); do
    [[ -d $out/bin ]] && printf '%s:' "$out/bin"
  done
}

tools() {
  log "Fetching tools and service packages from the flake's locked nixpkgs"
  local s
  PATH=$(nixbin nixpkgs-unstable borgbackup)$(nixbin nixpkgs-unstable sqlite)$(nixbin nixpkgs-unstable bubblewrap)$PATH
  for s in $SERVICES; do
    [[ -n ${SRC[$s]:-} ]] && PATH=$(nixbin "${SRC[$s]}" "$s")$PATH
  done
  export PATH
}

unlock() {
  [[ -s $SECRETS/borg-pass && -s $SECRETS/borg-ssh ]] && return
  log "Decrypting borg secrets with a master YubiKey (touch it when it blinks)"
  install -d -m 700 "$SECRETS"
  local ids=() f
  for f in "$flake_root"/nixos/config/secrets/pubkeys/yubikey-*.pub; do ids+=(-i "$f"); done
  (
    umask 077
    age -d "${ids[@]}" -o "$SECRETS/borg-pass" "$here/borg.age"
    age -d "${ids[@]}" -o "$SECRETS/borg-ssh" "$here/borg-ssh.age"
  )
  log "Secrets in $SECRETS (tmpfs). '$0 lock' wipes them."
}

# srv-data runs hourly at :00 and takes 1-7 min; its preHook breaks any lock.
# Stay clear of it so a concurrent compaction can't pull segments from under us.
check_window() {
  local m=$((10#$(date +%M)))
  if ((m >= 50 || m < 12)); then
    log "It's :$(date +%M) - the hourly srv-data backup runs around :00. Retry after :12."
    exit 1
  fi
}

list() {
  borg "${borg_args[@]}" list --last "${1:-5}" --format '{archive}{TAB}{time}{NL}'
}

# From the name (sauron-mordor-srv-data-2026-12-11T08:00:01), not `borg info`:
# that needs the chunks cache, which a fresh machine spends 10+ min building.
report_age() {
  local archive=$1
  log "Archive $archive ($((($(date +%s) - $(date -d "${archive: -19}" +%s)) / 60)) min old)"
}

extract() {
  local archive=$1 dest=$WORK/restore s paths=()
  rm -rf "$dest" && mkdir -p "$dest"
  local ex=() e
  for s in $SERVICES; do paths+=("srv/data/$s"); done
  for e in $EXCLUDES; do ex+=(--exclude "$e"); done
  log "Extracting ${paths[*]}"
  [[ -n $EXCLUDES ]] && note "skipping caches: $(echo $EXCLUDES)"
  local t0=$SECONDS
  (cd "$dest" && borg "${borg_args[@]}" extract "${ex[@]}" "::$archive" "${paths[@]}")
  for s in $SERVICES; do
    if [[ -d $dest/srv/data/$s ]]; then
      ok "$s: $(du -sh "$dest/srv/data/$s" | cut -f1)"
    else
      bad "$s: not in the archive"
    fi
  done
  log "Extracted in $((SECONDS - t0))s"
}

verify_files() {
  local s root db res l z
  log "Checking SQLite databases"
  for s in $SERVICES; do
    root=$WORK/restore/srv/data/$s
    while IFS= read -r -d '' db; do
      # Backups exclude *-wal, so this is the main file only: anything committed
      # but not yet checkpointed at backup time is missing from it.
      res=$(sqlite3 "$db" 'PRAGMA integrity_check;' 2>&1 | head -5)
      if [[ $res == ok ]]; then ok "$s/${db#"$root"/}"; else bad "$s/${db#"$root"/}: $res"; fi
    done < <(find "$root" \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -type f -print0)

    # The *arrs zip a consistent DB copy every week: a fallback if the live
    # DB in the archive is ever torn (System > Backup > Restore in the UI).
    if [[ -d $root/Backups/scheduled ]]; then
      z=$(find "$root/Backups/scheduled" -name '*.zip' -printf '%T@ %p\n' | sort -n | tail -1 | cut -d' ' -f2-)
      if [[ -n $z ]]; then
        ok "$s: app backup ${z##*/} ($((($(date +%s) - $(stat -c %Y "$z")) / 86400))d old)"
      else
        warn "$s: no app backup zip in Backups/scheduled"
      fi
    fi

    while IFS= read -r -d '' l; do
      warn "$s/${l#"$root"/} -> $(readlink "$l") (dangling here; NixOS tmpfiles recreates it)"
    done < <(find "$root" -xtype l -print0)
  done
}

# Everything boots in one sandbox: no network (only lo), and /srv a private
# tmpfs holding each restored /srv/data/<service> at its real path (the DBs
# store absolute paths) plus an empty /srv/media, as right after a rebuild.
boot() {
  local s binds=()
  for s in $SERVICES; do
    [[ -n ${SRC[$s]:-} ]] && binds+=(--bind "$WORK/restore/srv/data/$s" "/srv/data/$s")
  done
  rm -rf "$WORK/run" && mkdir -p "$WORK/run"
  log "Booting $SERVICES against the restored data (no network)"
  local rc=0
  bwrap --dev-bind / / --unshare-net --unshare-pid --die-with-parent \
    --tmpfs /srv "${binds[@]}" --dir /srv/media \
    --setenv RUN "$WORK/run" --setenv SERVICES "$SERVICES" \
    bash -c "$(declare -f ok bad warn note xmlval wait_up start_svc probe_jellyfin probe_arr sandbox); sandbox" || rc=$?
  failures=$((failures + rc))
}

# ---- everything below runs inside the sandbox ----

wait_up() { # wait_up NAME PID URL [CURL ARGS...]
  local name=$1 pid=$2 url=$3 i
  shift 3
  for ((i = 0; i < 300; i++)); do
    curl -sf "$@" "$url" >/dev/null 2>&1 && {
      ok "$name up after ${i}s"
      return 0
    }
    kill -0 "$pid" 2>/dev/null || {
      bad "$name exited during startup; last log lines:"
      tail -15 "$RUN/$name.out" | sed 's/^/       /'
      return 1
    }
    sleep 1
  done
  bad "$name not up after ${i}s"
  return 1
}

xmlval() { sed -n "s:.*<$1>\(.*\)</$1>.*:\1:p" "$2" | head -1; }

start_svc() {
  local s=$1 d=/srv/data/$1
  case $s in
  jellyfin)
    jellyfin --datadir "$d" --configdir "$d/config" --cachedir "$RUN/jellyfin-cache" \
      --logdir "$RUN/jellyfin-log" >"$RUN/$s.out" 2>&1 &
    ;;
  radarr) Radarr -nobrowser -data="$d" >"$RUN/$s.out" 2>&1 & ;;
  sonarr) Sonarr -nobrowser -data="$d" >"$RUN/$s.out" 2>&1 & ;;
  prowlarr) Prowlarr -nobrowser -data="$d" >"$RUN/$s.out" 2>&1 & ;;
  esac
  pids[$s]=$!
}

probe_jellyfin() {
  local pid=$1 d=/srv/data/jellyfin base info key h r port
  port=$(xmlval InternalHttpPort "$d/config/network.xml")
  base="http://127.0.0.1:${port:-8096}$(xmlval BaseUrl "$d/config/network.xml")"
  wait_up jellyfin "$pid" "$base/health" || return
  info=$(curl -sf "$base/System/Info/Public")
  note "$(jq -c '{ServerName, Version, StartupWizardCompleted}' <<<"$info")"
  [[ $(jq .StartupWizardCompleted <<<"$info") == true ]] &&
    ok "jellyfin: setup wizard already done (config restored)" ||
    bad "jellyfin: setup wizard would run - config was not restored"

  # Authenticate with an API key out of the restored DB (the ones Seerr,
  # janitorr etc. use), which also proves the auth tables survived.
  key=$(sqlite3 "$d/data/jellyfin.db" 'SELECT AccessToken FROM ApiKeys LIMIT 1;' 2>/dev/null || true)
  [[ -n $key ]] || {
    bad "jellyfin: no API key in jellyfin.db, can't test authenticated endpoints"
    return
  }
  h="Authorization: MediaBrowser Token=\"$key\""
  r=$(curl -sf -H "$h" "$base/Users") &&
    ok "jellyfin: $(jq length <<<"$r") users ($(jq '[.[] | select(.Policy.IsAdministrator)] | length' <<<"$r") admin)" ||
    bad "jellyfin: GET /Users failed"
  r=$(curl -sf -H "$h" "$base/Library/VirtualFolders") && {
    ok "jellyfin: $(jq length <<<"$r") libraries"
    jq -r '.[] | "\(.Name): \(.Locations | join(", "))"' <<<"$r" | while read -r l; do note "$l"; done
  } || bad "jellyfin: GET /Library/VirtualFolders failed"
  r=$(curl -sf -H "$h" "$base/Items/Counts") &&
    ok "jellyfin: items $(jq -c '{MovieCount, SeriesCount, EpisodeCount}' <<<"$r")" ||
    bad "jellyfin: GET /Items/Counts failed"
  r=$(curl -sf -H "$h" "$base/Plugins") && {
    ok "jellyfin: $(jq length <<<"$r") plugins"
    jq -r '.[] | "\(.Name) \(.Version): \(.Status)"' <<<"$r" | while read -r l; do note "$l"; done
  } || bad "jellyfin: GET /Plugins failed"
}

probe_arr() {
  local s=$1 pid=$2 d=/srv/data/$1 v=v3 base key r port
  declare -A defport=([radarr]=7878 [sonarr]=8989 [prowlarr]=9696)
  [[ $s == prowlarr ]] && v=v1
  key=$(xmlval ApiKey "$d/config.xml")
  port=$(xmlval Port "$d/config.xml")
  base="http://127.0.0.1:${port:-${defport[$s]}}$(xmlval UrlBase "$d/config.xml")/api/$v"
  wait_up "$s" "$pid" "$base/system/status" -H "X-Api-Key: $key" || return
  local get="curl -sf -H X-Api-Key:$key"
  note "$($get "$base/system/status" | jq -c '{appName, version}')"
  case $s in
  radarr)
    r=$($get "$base/movie") &&
      ok "radarr: $(jq length <<<"$r") movies, $(jq '[.[] | select(.monitored)] | length' <<<"$r") monitored (what a rebuild re-downloads)" ||
      bad "radarr: GET /movie failed"
    ;;
  sonarr)
    r=$($get "$base/series") &&
      ok "sonarr: $(jq length <<<"$r") series, $(jq '[.[] | select(.monitored)] | length' <<<"$r") monitored, $(jq '[.[].statistics.episodeFileCount // 0] | add' <<<"$r") episode files on record" ||
      bad "sonarr: GET /series failed"
    ;;
  prowlarr)
    r=$($get "$base/indexer") && ok "prowlarr: $(jq length <<<"$r") indexers ($(jq '[.[] | select(.enable)] | length' <<<"$r") enabled)" || bad "prowlarr: GET /indexer failed"
    r=$($get "$base/applications") && ok "prowlarr: syncs to $(jq -r '[.[].name] | join(", ")' <<<"$r")" || bad "prowlarr: GET /applications failed"
    return
    ;;
  esac
  r=$($get "$base/rootfolder") && ok "$s: root folders $(jq -r '[.[].path] | join(", ")' <<<"$r")" || bad "$s: GET /rootfolder failed"
  r=$($get "$base/qualityprofile") && ok "$s: $(jq length <<<"$r") quality profiles" || bad "$s: GET /qualityprofile failed"
  r=$($get "$base/downloadclient") && ok "$s: download clients $(jq -r '[.[].name] | join(", ")' <<<"$r")" || bad "$s: GET /downloadclient failed"
  r=$($get "$base/indexer") && ok "$s: $(jq length <<<"$r") indexers" || bad "$s: GET /indexer failed"
}

sandbox() {
  failures=0
  declare -A pids
  local s
  for s in $SERVICES; do start_svc "$s"; done
  for s in $SERVICES; do
    case $s in
    jellyfin) probe_jellyfin "${pids[$s]}" ;;
    radarr | sonarr | prowlarr) probe_arr "$s" "${pids[$s]}" ;;
    esac
  done
  local errs
  errs=$(cat "$RUN"/*.out "$RUN"/jellyfin-log/*.log 2>/dev/null |
    grep -E '\[(ERR|FTL)\]|\|(Error|Fatal)\|' |
    grep -vE 'Name or service not known|Network is unreachable|HttpRequestException|SocketException|No such host|Name does not resolve|Temporary failure in name resolution' |
    sort -u | head -20 || true)
  if [[ -z $errs ]]; then
    ok "no errors in startup logs (network failures ignored)"
  else
    warn "errors in startup logs (all logs: $RUN):"
    while read -r l; do note "${l:0:220}"; done <<<"$errs"
  fi
  kill "${pids[@]}" 2>/dev/null
  wait 2>/dev/null
  return $failures
}

# ---- main ----

cmd=${1:-run}
case $cmd in
unlock) unlock ;;
lock)
  rm -rf "$SECRETS"
  log "Secrets wiped"
  ;;
clean)
  rm -rf "$SECRETS" "$WORK"
  log "Secrets and $WORK wiped"
  ;;
list)
  tools
  unlock
  list "${2:-5}"
  ;;
run)
  tools
  unlock
  check_window
  archive=${2:-$(list 1 | cut -f1)}
  report_age "$archive"
  extract "$archive"
  verify_files
  boot
  if ((failures)); then
    log "RESTORE TEST FAILED: $failures check(s)"
    exit 1
  fi
  log "Restore test passed. Restored data: $WORK/restore ('$0 clean' to remove)"
  ;;
*)
  sed -n '2,16p' "$0"
  exit 2
  ;;
esac
