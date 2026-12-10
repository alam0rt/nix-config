#!/usr/bin/env bash
# Run borg against any of sauron's rsync.net repos from any machine, with no
# help from sauron: the passphrase and ssh key are decrypted from this repo
# with a master YubiKey (one touch per session, kept on tmpfs).
#
# Usage: scripts/borg.sh REPO [BORG ARGS...]
#   scripts/borg.sh mordor/srv/data list --last 5
#   scripts/borg.sh mordor/vault extract ::ARCHIVE srv/vault
#
# Repos: mordor/srv/data, mordor/vault, mordor/share/sam, mordor/share/emma.
# `nixos/sauron/borg/restore-test.sh lock` wipes the secrets.
#
# Reads take a lock by default, and the hourly srv-data job breaks any lock
# before it runs (around :00). For read-only commands, add --bypass-lock.
set -euo pipefail

[[ $# -ge 1 ]] || {
  sed -n '6,13p' "$0"
  exit 2
}
repo=$1
shift

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
secrets=${XDG_RUNTIME_DIR:-/tmp}/borg-restore-test
"$root/nixos/sauron/borg/restore-test.sh" unlock

export BORG_REPO=hk1068@hk1068.rsync.net:$repo
export BORG_PASSCOMMAND="cat $secrets/borg-pass"
export BORG_RSH="ssh -i $secrets/borg-ssh -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
export BORG_REMOTE_PATH=borg14
export BORG_RELOCATED_REPO_ACCESS_IS_OK=yes

if command -v borg >/dev/null; then
  exec borg "$@"
fi
rev=$(jq -r '.nodes[.nodes.root.inputs["nixpkgs-unstable"]].locked.rev' "$root/flake.lock")
exec nix shell "github:NixOS/nixpkgs/$rev#borgbackup" -c borg "$@"
