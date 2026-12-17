# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

### Format
```bash
nix fmt
# or via make:
make fmt
```

### Build a host
```bash
# Build for current hostname (default)
make build

# Build for a specific host
TARGET_HOST=sauron make build
# Builds are offloaded to sauron (BUILD_HOST)
```

### Apply NixOS config locally
```bash
sudo nixos-rebuild switch --flake .#<hostname>
```

### Apply home-manager config
```bash
home-manager switch --flake .#<username>
```

### Debug / inspect the flake
```bash
nix repl
> :lf .
```

### Secrets management (agenix-rekey)
```bash
# Edit a secret
nix run '.#agenix-rekey.x86_64-linux.edit-view' -- secrets/some-secret.age

# Rekey all secrets (after adding hosts or changing keys)
nix run '.#agenix-rekey.x86_64-linux.rekey'

# Generate a new secret
nix run '.#agenix-rekey.x86_64-linux.generate'
```

## Architecture

This is a NixOS + home-manager flake managing multiple hosts and a shared home environment.

### Flake structure
- **`flake.nix`** — defines inputs, NixOS configurations for `sauron`, `desktop`, `laptop`, and a default dev shell with `agenix-rekey`
- **`overlays/`** — three overlays applied everywhere: `additions` (custom pkgs), `modifications` (package patches), `unstable-packages` (exposes `pkgs.unstable` from nixpkgs-unstable)
- **`pkgs/`** — custom package derivations imported via the `additions` overlay
- **`modules/nixos`** and **`modules/home-manager`** — reusable exported modules (e.g. `vllm`, `reclaimer`)

### NixOS layer (`nixos/`)
- **`nixos/configuration.nix`** — shared base: overlays, nix settings, SSH, boot loader, zsh, agenix
- **`nixos/config/common/`** — nix GC/optimise, users, server defaults
- **`nixos/config/secrets/`** — agenix-rekey configuration; rekeyed secrets stored in `secrets/rekeyed/<hostname>/`
- **`nixos/<hostname>/configuration.nix`** — host-specific config that imports the shared base plus host services
- `sauron` is the primary server. Enabled services are exactly the uncommented imports in `nixos/sauron/configuration.nix` — currently fail2ban, maubot, mumble (murmur), borg, tailscale, vaultwarden, qbittorrent, NAS, unifi, mail, media (Jellyfin + *arrs), tdarr, nginx, syncthing, monitoring, UPS, home-assistant, pvpgn, bwapi, reclaimer, gogglebox, muay, guide and radar. Some module directories are parked with their import commented out (`models`, `llama-cpp`, `calibre`); check the import list before assuming a service is live.
- `nixos/sauron/unifi` is the UniFi Network controller for the house APs: native `services.unifi` (not a container) with `pkgs.unstable.unifi` and a binary MongoDB 8.0 (`mongodb-ce` pinned, nothing compiles). It keeps the old container's ports — inform on 8081, UI on 8444 — via `system.properties` in `preStart`, firewalled to the LAN; state in `/srv/data/unifi-native` bind-mounted on `/var/lib/unifi`. See its `README.md` for the cut-over and rollback.
- `nixos/sauron/pvpgn` is a Battle.net server emulator for StarCraft 1.16.1 and `nixos/sauron/bwapi` is a headless BWAPI bot ladder. They are *not* connected — BWAPI bots cannot join a PvPGN server. Each directory has a `README.md` explaining why.
- `nixos/sauron/calibre` (parked — import commented out until its agenix secret is rekeyed) is the ebook library: calibre-web from nixpkgs at `books.iced.cool` (its own login, not tailscaleAuth — the Kindle is not on the tailnet; for now nginx allows only home's public IPs, read from CF-Connecting-IP since `*.iced.cool` is Cloudflare-proxied), an SMB drop folder imported by `calibredb add`, and KOReader on a jailbroken Kindle syncing over OPDS. The admin password comes from an agenix secret because calibre-web ships `admin`/`admin123`; see its `README.md`.
- `nixos/sauron/reclaimer` runs Halo 3 multiplayer servers (Project Reclaimer) using the exported `modules/nixos/reclaimer.nix` (`services.reclaimer`): since 0.10 upstream's native Linux server, one `reclaimer.service` whose supervisor runs every server, from a writable program copy (seeded from `pkgs/project-reclaimer-dedicated`, kept current by upstream's `auto_update`, run through nix-ld). Halo 3's game files come from Steam (`reclaimer-fetch-game`) or an MCC install; see its `README.md`.
- `nixos/sauron/gogglebox` is `gogglebox.iced.cool`, a fake TV channel looping the retro ads/trailers in `/srv/share/public/intros`. It is nginx only: every browser syncs to the server clock (`/now`) and plays the same spot of a shared schedule. `build-schedule.sh`, run by hand on sauron, writes `intros/gogglebox.json`. It is DNS-only (grey-cloud A record), not Cloudflare-proxied, so it has no `onlyCloudflare`.
- `nixos/sauron/muay` is `muay.iced.cool`, a browse-and-watch page for `/srv/share/public/muay_thai_library` (yt-dlp downloads of the Muay Thai Library Patreon). The page itself lives on the share at `/srv/share/public/www/muay` (not in this repo); it reads nginx's JSON autoindex of the library at `/media/` and parses titles from the filenames. `build-durations.sh`, run by hand on sauron after a sync, writes `durations.json`. DNS-only like gogglebox.
- `nixos/sauron/guide` is `guide.iced.cool`, a retro cable "program guide" of upcoming episodes and films. An hourly `program-guide.service` (`build-listings.sh`) reads Sonarr/Radarr calendars and Seerr requests via `LoadCredential` and writes a whitelisted `/var/lib/program-guide/listings.json`; the static page in `www/` renders it. Cloudflare-proxied with `onlyCloudflare`, and restricted to Australia by an nginx check on `CF-IPCountry`.
- `nixos/sauron/radar` is `radar.iced.cool`, the Bureau of Meteorology's old radar loops for browsers and `curl`. `bomradar.service` runs `pkgs/bomradar` (built from a release of `alam0rt/bomradar`; to update, change `version` and `hash`) on 127.0.0.1:8023, stateless, fetching from the Bureau's public FTP server on request. Cloudflare-proxied with `onlyCloudflare`.
- Not everything lives here. Matrix/Synapse, Keycloak and other services run on the `omar` Kubernetes cluster in the sibling `ops-kube` repo. `nixos/sauron/monitoring/alertmanager-matrix.nix` posts alerts *to* that Matrix — it is unrelated to hosting it.
- `desktop` and `laptop` are workstation configs

### Home-manager layer (`home-manager/`)
- **`home-manager/common.nix`** — shared home config: zsh, git, fzf, direnv, kitty, jujutsu, packages
- **`home-manager/linux.nix`** — Linux-specific home additions
- **`home-manager/config/`** — per-app configs (firefox, emacs, vscode, vim, kubernetes, ghostty, niri, etc.)
- Packages from `pkgs.unstable` (e.g. `go`, `podman`, `claude-code`) are accessed via the `unstable-packages` overlay

### Secrets
Secrets use [agenix-rekey](https://github.com/oddlama/agenix-rekey) with YubiKey FIDO2-HMAC master identities. Rekeyed secrets are committed to git under `nixos/config/secrets/rekeyed/`. See `nixos/config/secrets/agenix.md` for full workflow.

### Key conventions
- Use `pkgs.unstable.<name>` for packages that need to track nixpkgs-unstable
- `alejandra` is the Nix formatter (`nix fmt`)
- Channels are disabled; all inputs go through the flake
- `nix-ld` is enabled system-wide for running unpatched binaries

## Skill routing

When the user's request matches an available skill, ALWAYS invoke it using the Skill
tool as your FIRST action. Do NOT answer directly, do NOT use other tools first.
The skill has specialized workflows that produce better results than ad-hoc answers.

Key routing rules:
- Product ideas, "is this worth building", brainstorming → invoke office-hours
- Bugs, errors, "why is this broken", 500 errors → invoke investigate
- Ship, deploy, push, create PR → invoke ship
- QA, test the site, find bugs → invoke qa
- Code review, check my diff → invoke review
- Update docs after shipping → invoke document-release
- Weekly retro → invoke retro
- Design system, brand → invoke design-consultation
- Visual audit, design polish → invoke design-review
- Architecture review → invoke plan-eng-review
- Save progress, checkpoint, resume → invoke checkpoint
- Code quality, health check → invoke health
