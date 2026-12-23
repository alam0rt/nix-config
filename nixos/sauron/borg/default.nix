{
  config,
  lib,
  pkgs,
  ...
}: let
  user = "hk1068";
  host = "${user}.rsync.net";
  repo = "${user}@${host}";
  environment = {
    # Keepalives: a dead connection makes ssh exit within ~3 min, so borg
    # fails instead of blocking. Without them, the srv-data run started
    # 2026-11-30 15:00 hung silently for 8 days, until a reboot.
    BORG_RSH = lib.concatStringsSep " " [
      "ssh -i ${config.age.secrets.borg-ssh.path}"
      "-o ConnectTimeout=30"
      "-o ServerAliveInterval=30"
      "-o ServerAliveCountMax=6"
    ];
    BORG_RELOCATED_REPO_ACCESS_IS_OK = "1";
  };

  # A run that dies without cleaning up (killed by RuntimeMaxSec, a dropped
  # connection, or a crash/reboot) leaves lock.exclusive in the remote repo.
  # borg's own stale-lock check only looks at whether the PID is alive on
  # this host, which after a reboot can be an unrelated process, so the
  # lock stays and every later run fails (2026-12-08 onwards, 27 failures).
  #
  # Breaking it before each run is safe because sauron is each repo's only
  # client and systemd never runs two instances of the same job. The scan
  # skips the break when any other borg process here is using this repo,
  # e.g. a manual `borg-job-<name>` run. No pgrep: procps isn't on the
  # unit's PATH.
  breakStaleLock = ''
    others=0
    for d in /proc/[0-9]*; do
      [ "$d" = "/proc/$$" ] && continue
      # borg is a Python script: argv is python3 /nix/store/…/bin/.borg-wrapped …
      mapfile -d "" -t argv < "$d/cmdline" 2>/dev/null || continue
      [[ "''${argv[1]:-}" == */.borg-wrapped ]] || continue
      cmd="''${argv[*]}"
      if [[ "$cmd" == *"$BORG_REPO"* ]] \
        || tr '\0' '\n' < "$d/environ" 2>/dev/null | grep -qxF "BORG_REPO=$BORG_REPO"; then
        others=1
      fi
    done
    if [ "$others" = 0 ]; then
      borg break-lock "''${extraArgs[@]}" || echo "break-lock failed; continuing" >&2
    else
      echo "another borg process is using $BORG_REPO; not breaking its lock" >&2
    fi
  '';

  # Hard cap on each run, so a hang still ends in a failed unit (and the
  # BorgBackupFailed alert). The unit is Type=simple, so this is
  # RuntimeMaxSec; TimeoutStartSec would not apply. systemd's SIGTERM lets
  # borg release its lock itself; if it can't, breakStaleLock catches it.
  # Normal runs: srv-data 1-7 min, share-sam ~1 h, the others minutes.
  runtimeMax = {
    mordor-srv-data = "2h";
    mordor-vault = "8h";
    mordor-share-sam = "8h";
    mordor-share-emma = "8h";
  };
in {
  environment.systemPackages = with pkgs; [borgbackup];

  age.secrets.borg.rekeyFile = ./borg.age;
  age.secrets.borg-ssh = {
    rekeyFile = ./borg-ssh.age;
    generator.script = "ssh-ed25519";
    mode = "0600";
  };

  age.secrets.borg-ssh-public = {
    rekeyFile = ./borg-ssh-public.age;
    generator = {
      dependencies = {
        inherit (config.age.secrets) borg-ssh;
      };
      script = {
        pkgs,
        decrypt,
        lib,
        deps,
        file,
        ...
      }: ''
        pub=$(ssh-keygen -y -f <(${decrypt} ${lib.escapeShellArg deps.borg-ssh.file}))
        if [ -z "$pub" ]; then
          echo "Failed to generate public key" >&2
          exit 1
        fi
        echo "$pub"
      '';
    };
  };

  systemd.services =
    lib.mapAttrs' (name: max:
      lib.nameValuePair "borgbackup-job-${name}" {
        serviceConfig.RuntimeMaxSec = max;
      })
    runtimeMax;

  services.borgbackup.jobs = let
    # Retention for daily jobs: ~1 year of history with thinning
    dailyPrune = {
      keep = {
        daily = 7;
        weekly = 4;
        monthly = 12;
      };
    };
  in {
    mordor-vault = {
      paths = "/srv/vault";
      repo = "${repo}:mordor/vault";
      doInit = true;
      encryption = {
        mode = "repokey-blake2";
        passCommand = "cat ${config.age.secrets.borg.path}";
      };
      extraArgs = ["--remote-path=borg14"];
      environment = environment;
      preHook = breakStaleLock;
      compression = "auto,zstd";
      startAt = "daily";
      prune = dailyPrune;
    };
    mordor-srv-data = {
      paths = "/srv/data";
      repo = "${repo}:mordor/srv/data";
      doInit = true;
      encryption = {
        mode = "repokey-blake2";
        passCommand = "cat ${config.age.secrets.borg.path}";
      };
      exclude = [
        "*.db-wal" # SQLite write-ahead log files
        "*.db-shm" # SQLite shared memory files
        "*.db-journal" # SQLite rollback journals
        # Logs: churn constantly and are regenerable. The jellyfin log
        # changing mid-backup is what was failing this job.
        "/srv/data/*/log"
        "/srv/data/*/logs"
        "*.log"
        "*.log.*"
        # Jellyfin caches/transcodes: large, regenerable, in flux
        "/srv/data/jellyfin/cache"
        "/srv/data/jellyfin/transcodes"
        # In-flux / temporary files
        "*.tmp"
        "*.part"
        "*.partial"
      ];
      extraArgs = ["--remote-path=borg14"];
      environment = environment;
      preHook = breakStaleLock;
      compression = "auto,zstd";
      # Live services write during the backup window; a benign "file changed
      # while we backed it up" warning (borg exit 1) should not fail the job.
      # Real errors (borg exit 2) still fail the unit.
      failOnWarnings = false;
      startAt = "hourly";
      prune.keep = {
        hourly = 48; # 2 days of hourly snapshots
        daily = 14;
        weekly = 8;
        monthly = 12;
      };
    };
    mordor-share-sam = {
      paths = "/srv/share/sam";
      # Downloaded models and working files: large, and easy to get again.
      exclude = [
        "/srv/share/sam/comfyui/models"
        "/srv/share/sam/comfyui/.downloads"
        "/srv/share/sam/btm-hd-films/.cache"
      ];
      repo = "${repo}:mordor/share/sam";
      doInit = true;
      encryption = {
        mode = "repokey-blake2";
        passCommand = "cat ${config.age.secrets.borg.path}";
      };
      extraArgs = ["--remote-path=borg14"];
      environment = environment;
      preHook = breakStaleLock;
      compression = "auto,zstd";
      startAt = "daily";
      prune = dailyPrune;
    };
    mordor-share-emma = {
      paths = "/srv/share/emma";
      repo = "${repo}:mordor/share/emma";
      doInit = true;
      encryption = {
        mode = "repokey-blake2";
        passCommand = "cat ${config.age.secrets.borg.path}";
      };
      extraArgs = ["--remote-path=borg14"];
      environment = environment;
      preHook = breakStaleLock;
      compression = "auto,zstd";
      startAt = "daily";
      prune = dailyPrune;
    };
  };
}
