{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.server;

  janitorrConfig = pkgs.writeText "janitorr-application.yml" ''
    server:
      port: 8978

    logging:
      level:
        com.github.schaka: INFO
      file:
        name: "/logs/janitorr.log"

    file-system:
      access: true
      validate-seeding: true
      from-scratch: true
      leaving-soon-dir: "/srv/data/janitorr/leaving-soon"
      media-server-leaving-soon-dir: "/srv/data/janitorr/leaving-soon"
      free-space-check-dir: "/srv/media"

    clients:
      sonarr:
        enabled: true
        url: "http://127.0.0.1:${toString config.services.sonarr.settings.server.port}"
      radarr:
        enabled: true
        url: "http://127.0.0.1:${toString config.services.radarr.settings.server.port}"
      jellyfin:
        enabled: true
        url: "http://127.0.0.1:8096"
        username: ""
        password: ""
      jellyseerr:
        enabled: true
        url: "http://127.0.0.1:${toString config.services.seerr.port}"

    application:
      dry-run: true
      run-once: true
      whole-tv-show: false
      leaving-soon: 7d
      leaving-soon-threshold-offset-percent: 5
      exclusion-tags:
        - "kino"
      media-deletion:
        enabled: true
        movie-expiration:
          5: 30d
          10: 60d
          15: 90d
          20: 120d
        season-expiration:
          5: 30d
          10: 60d
          15: 90d
          20: 120d
      tag-based-deletion:
        enabled: false
        minimum-free-disk-percent: 100
        schedules: []
      episode-deletion:
        enabled: false
  '';

  # Custom menu links for the Jellyfin web client sidebar.
  # https://jellyfin.org/docs/general/clients/web-config/#custom-menu-links
  # `icon` is a Material Icons name; omitting it falls back to a generic link icon.
  jellyfinMenuLinks = [
    {
      name = "Requests";
      icon = "playlist_add";
      url = "https://requests.iced.cool";
    }
    {
      name = "2026 Wrapped";
      icon = "auto_awesome";
      url = "https://wrapped.iced.cool";
    }
  ];

  # config.json ships inside the read-only jellyfin-web store path, so copy the
  # web root out and splice menuLinks into the stock config (preserving upstream
  # themes/plugins) rather than hand-maintaining a whole config.json.
  jellyfinWeb =
    pkgs.runCommand "jellyfin-web-${pkgs.unstable.jellyfin-web.version}-menulinks" {
      nativeBuildInputs = [pkgs.jq];
      menuLinks = builtins.toJSON jellyfinMenuLinks;
      passAsFile = ["menuLinks"];
    } ''
      mkdir -p $out/share
      cp -r --no-preserve=mode ${pkgs.unstable.jellyfin-web}/share/jellyfin-web $out/share/jellyfin-web
      jq --slurpfile links "$menuLinksPath" '.menuLinks = $links[0]' \
        ${pkgs.unstable.jellyfin-web}/share/jellyfin-web/config.json \
        > $out/share/jellyfin-web/config.json
    '';

  # The server wrapper hardcodes --webdir=${jellyfin-web}, so point it at ours.
  jellyfinPackage = pkgs.unstable.jellyfin.override {jellyfin-web = jellyfinWeb;};

  # Proxy buffer sizing for the Jellyfin vhosts.
  #
  # A 6s HLS segment of a direct-streamed 9.4 Mbps 1080p WEB-DL is ~7 MB, against
  # nginx defaults totalling 32-64 KB (8 buffers of 4k/8k). Every segment
  # therefore overflowed to a temporary file under /tmp — 2395 "buffered to a
  # temporary file" warnings in one evening, 1333 for a single remote viewer —
  # which is pointless disk churn on the hot path of every stream.
  #
  # 32 x 512k holds a whole segment with headroom, and buffers are allocated
  # lazily per request so this is a ceiling rather than a per-connection cost.
  # proxy_max_temp_file_size 0 then forbids the spill outright: a client slower
  # than Jellyfin now applies backpressure upstream instead of spooling to disk.
  #
  # Applied to both vhosts because both proxy the same Jellyfin instance —
  # tv.samlockart.com is the public one that remote viewers hit, and
  # tv.${cfg.domain} is the tailscale-internal one.
  # Allowed Hosts for the *arrs (Host-header filtering, new in Radarr 6 /
  # Prowlarr 3 / Sonarr 4). Left blank, Radarr and Prowlarr raise the "Allowed
  # Hosts Not Configured" health warning because their Authentication Required
  # is "Disabled for Local Addresses": anything that can make a browser send a
  # request to them under any hostname (DNS rebinding) gets the unauthenticated
  # local UI/API. https://wiki.servarr.com/radarr/system#allowed-hosts-not-configured
  #
  # The apps always add localhost, 127.0.0.1, [::1] and the machine name
  # ("sauron") on top of this list, so recyclarr, janitorr and Prowlarr's app
  # sync (all on localhost) are unaffected. Listed here: the tailscaleAuth
  # vhost, plus the LAN and tailnet IPs for direct :port access, which
  # openFirewall still allows.
  #
  # Set through the env var (<APP>__SERVER__ALLOWEDHOSTS), which overrides
  # config.xml, so the field in the UI no longer takes effect.
  arrAllowedHosts = name:
    lib.concatStringsSep "," [
      "${name}.${cfg.domain}"
      "192.168.1.109"
      "100.64.0.4"
    ];

  jellyfinProxyBuffers = ''
    proxy_buffer_size 256k;
    proxy_buffers 32 512k;
    proxy_busy_buffers_size 1m;
    proxy_max_temp_file_size 0;
  '';
in {
  environment.systemPackages = with pkgs; [
    jellyfinPackage
    jellyfinWeb
    unstable.jellyfin-ffmpeg
  ];

  services.seerr = {
    enable = true;
    # Public at requests.iced.cool with no tailscale auth in front. nixos-26.05
    # is stuck on 3.2.0, which predates the /avatarproxy path traversal to RCE
    # (GHSA-mc6w-69r3-62h8, fixed 3.4.0) and two user-data leaks (fixed 3.5.0).
    package = pkgs.unstable.seerr;
    openFirewall = true;
  };

  age.secrets."sonarr-api-key" = {
    rekeyFile = ./sonarr-api-key.age;
    owner = "recyclarr";
    group = "recyclarr";
    mode = "0440";
  };

  age.secrets."radarr-api-key" = {
    rekeyFile = ./radarr-api-key.age;
    owner = "recyclarr";
    group = "recyclarr";
    mode = "0440";
  };

  age.secrets."janitorr-env" = {
    rekeyFile = ./janitorr-env.age;
    mode = "0440";
  };

  services.recyclarr = {
    enable = true;
    schedule = "daily";
    configuration = {
      radarr = {
        movies = {
          api_key = {
            _secret = config.age.secrets."radarr-api-key".path;
          };
          base_url = "http://localhost:${toString config.services.radarr.settings.server.port}/";
          delete_old_custom_formats = true;
          # recyclarr v8's official config-templates repo no longer ships
          # include templates, so the old `include: hd-bluray-web` no longer
          # resolves. Inline the "HD Bluray + WEB" template instead (trash-ids
          # mirror radarr/templates/hd-bluray-web.yml from config-templates).
          quality_definition = {type = "movie";};
          quality_profiles = [
            {
              trash_id = "d1d67249d3890e49bc12e275d989a7e9"; # HD Bluray + WEB
              reset_unmatched_scores = {enabled = true;};
            }
          ];
          custom_format_groups = {
            add = [
              {
                trash_id = "f8bf8eab4617f12dfdbd16303d8da245"; # [Optional] Golden Rule HD
                select = ["dc98083864ea246d05a42df0d05f81cc"]; # x265 (HD)
              }
              {
                trash_id = "a3ac6af01d78e4f21fcb75f601ac96df"; # [Unwanted] Unwanted Formats
                select = [
                  "b8cd450cbfa689c0259a01d9e29ba3d6" # 3D
                  "cae4ca30163749b891686f95532519bd" # AV1
                  "b6832f586342ef70d9c128d40c07b872" # Bad Dual Groups
                  "cc444569854e9de0b084ab2b8b1532b2" # Black and White Editions
                  "ed38b889b31be83fda192888e2286d83" # BR-DISK
                  "0a3f082873eb454bde444150b70253cc" # Extras
                  "e6886871085226c3da1830830146846c" # Generated Dynamic HDR
                  "90a6f9a284dff5103f6346090e6280c8" # LQ
                  "e204b80c87be9497a8a6eaff48f72905" # LQ (Release Title)
                  "712d74cd88bceb883ee32f773656b1f5" # Sing-Along Versions
                  "bfd8eb01832d646a0a89c4deb46f8564" # Upscaled
                ];
              }
            ];
          };
        };
      };
      sonarr = {
        tv = {
          api_key = {
            _secret = config.age.secrets."sonarr-api-key".path;
          };
          base_url = "http://localhost:${toString config.services.sonarr.settings.server.port}/";
          delete_old_custom_formats = true;
          # Inlined "WEB-1080p" template (see radarr note above); mirrors
          # sonarr/templates/web-1080p.yml from the config-templates repo.
          quality_definition = {type = "series";};
          quality_profiles = [
            {
              trash_id = "72dae194fc92bf828f32cde7744e51a1"; # WEB-1080p
              reset_unmatched_scores = {enabled = true;};
            }
          ];
          custom_format_groups = {
            add = [
              {
                trash_id = "158188097a58d7687dee647e04af0da3"; # [Optional] Golden Rule HD
                select = ["47435ece6b99a0b477caf360e79ba0bb"]; # x265 (HD)
              }
              {
                trash_id = "85fae4a2294965b75710ef2989c850eb"; # [Streaming Services] HD/UHD boost
                select = [
                  "218e93e5702f44a68ad9e3c6ba87d2f0" # HD Streaming Boost
                  "43b3cf48cb385cd3eac608ee6bca7f09" # UHD Streaming Boost
                ];
              }
              {
                trash_id = "59c3af66780d08332fdc64e68297098f"; # [Unwanted] Unwanted Formats
                select = [
                  "15a05bc7c1a36e2b57fd628f8977e2fc" # AV1
                  "32b367365729d530ca1c124a0b180c64" # Bad Dual Groups
                  "85c61753df5da1fb2aab6f2a47426b09" # BR-DISK
                  "6f808933a71bd9666531610cb8c059cc" # BR-DISK (BTN)
                  "fbcb31d8dabd2a319072b84fc0b7249c" # Extras
                  "9c11cd3f07101cdba90a2d81cf0e56b4" # LQ
                  "e2315f990da2e2cbfc9fa5b7a6fcfe48" # LQ (Release Title)
                  "23297a736ca77c0fc8e70f8edd7ee56c" # Upscaled
                ];
              }
            ];
          };
        };
      };
    };
  };

  services.nginx = {
    virtualHosts."tv.samlockart.com" = {
      forceSSL = true;
      enableACME = true;
      extraConfig = jellyfinProxyBuffers;
      locations."/metrics" = {
        extraConfig = ''
          allow 127.0.0.1;
          deny all;
        '';
        proxyPass = "http://127.0.0.1:8096";
        recommendedProxySettings = true;
      };
      # proxyWebsockets: Jellyfin's /socket carries SyncPlay, remote control
      # and live session updates; without the Upgrade/Connection headers the
      # handshake never completes. Set on "/" rather than a separate /socket
      # location (as Jellyfin's docs do) to match the tailnet vhost below.
      locations."/" = {
        proxyPass = "http://127.0.0.1:8096";
        recommendedProxySettings = true;
        proxyWebsockets = true;
      };
      locations."~* /Users/AuthenticateByName" = {
        proxyPass = "http://127.0.0.1:8096";
        recommendedProxySettings = true;
        extraConfig = ''
          limit_req zone=login burst=3 nodelay;
        '';
      };
    };
    virtualHosts."requests.iced.cool" = {
      forceSSL = true;
      useACMEHost = "iced.cool";
      # Cloudflare-proxied: refuse direct-to-WAN-IP requests, and key the
      # login limit_req below on the real visitor rather than the CF edge.
      extraConfig = (import ../nginx/cloudflare.nix).onlyCloudflare;
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString config.services.seerr.port}";
        recommendedProxySettings = true;
      };
      locations."/api/v1/auth/local" = {
        proxyPass = "http://127.0.0.1:${toString config.services.seerr.port}";
        recommendedProxySettings = true;
        extraConfig = ''
          limit_req zone=login burst=3 nodelay;
        '';
      };
    };
    virtualHosts."jellyseerr.${cfg.domain}" = {
      forceSSL = true;
      useACMEHost = cfg.domain;
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString config.services.seerr.port}";
        recommendedProxySettings = true;
      };
    };
    virtualHosts."tv.${cfg.domain}" = {
      forceSSL = true;
      useACMEHost = cfg.domain;

      extraConfig = jellyfinProxyBuffers;
      # Websockets on "/" itself, not a separate /socket location: tailscaleAuth
      # only adds its auth_request to "/", so a /socket block would skip it.
      locations."/" = {
        proxyPass = "http://127.0.0.1:8096";
        recommendedProxySettings = true;
        proxyWebsockets = true;
      };
    };
    virtualHosts."sonarr.${cfg.domain}" = {
      forceSSL = true;
      useACMEHost = cfg.domain;
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString config.services.sonarr.settings.server.port}";
        recommendedProxySettings = true;
      };
    };
    virtualHosts."jackett.${cfg.domain}" = {
      forceSSL = true;
      useACMEHost = cfg.domain;
      locations."/" = {
        proxyPass = "http://127.0.0.1:9117";
        recommendedProxySettings = true;
      };
    };
    virtualHosts."prowlarr.${cfg.domain}" = {
      forceSSL = true;
      useACMEHost = cfg.domain;
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString config.services.prowlarr.settings.server.port}";
        recommendedProxySettings = true;
      };
    };
    virtualHosts."bazarr.${cfg.domain}" = {
      forceSSL = true;
      useACMEHost = cfg.domain;
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString config.services.bazarr.listenPort}";
        recommendedProxySettings = true;
      };
    };
    virtualHosts."radarr.${cfg.domain}" = {
      forceSSL = true;
      useACMEHost = cfg.domain;
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString config.services.radarr.settings.server.port}";
        recommendedProxySettings = true;
      };
    };
  };

  services.jellyfin = {
    package = jellyfinPackage;
    enable = true;
    openFirewall = true;
    dataDir = "/srv/data/jellyfin";
    cacheDir = "/var/cache/jellyfin"; # leave on ssd
  };

  # Jellyfin's TranscodingTempPath (set in encoding.xml) is
  # /var/lib/jellyfin/transcodes. Back it with a RAM tmpfs so the churny
  # HLS segment writes/reads during NVENC transcoding never touch disk.
  # Sized/capped at 12G: a tmpfs is swap-backed and bounded, so it can never
  # OOM the host — worst case a stream hits ENOSPC. It shares RAM with the
  # ZFS ARC (which shrinks under pressure). Box only has 62G, so keep modest.
  fileSystems."/var/lib/jellyfin/transcodes" = {
    device = "tmpfs";
    fsType = "tmpfs";
    options = [
      "size=12G"
      "mode=0700"
      "uid=jellyfin"
      "gid=jellyfin"
      "noexec"
      "nosuid"
      "nodev"
    ];
  };
  # Don't start Jellyfin until the transcode tmpfs is mounted, otherwise it
  # would write into the underlying dir and get shadowed by the later mount.
  systemd.services.jellyfin.unitConfig.RequiresMountsFor = [
    "/var/lib/jellyfin/transcodes"
    "/srv/cache"
  ];

  # Jellyfin extracts every subtitle track of a file the first time it's played
  # (EnableSubtitleExtraction, needed so clients get subtitles without a
  # burn-in transcode) into <dataDir>/data/subtitles. That path is hardcoded
  # (PathManager.SubtitleCachePath; 10.11 moved it there from the cache dir),
  # so no setting can move it. On 2026-12-11 it held 17.8 of the 21G in
  # /srv/data, 15.75G of it PGS bitmap tracks (.sup) from Blu-ray remuxes,
  # making it 85% of every hourly borg run and of the restore. Text subtitles
  # downloaded by Jellyfin are unaffected: SaveSubtitlesWithMedia puts those
  # next to the video. Everything in here is re-extracted from the media on
  # demand, so losing it costs nothing.
  #
  # The bind mount exists only in Jellyfin's mount namespace. Everything
  # else, borg and zfs-auto-snapshot included, sees the real, empty
  # data/subtitles.
  #
  # One-off, as root, BEFORE the first switch with this (the mount isn't
  # nofail, so a missing dataset fails local-fs.target):
  #
  #   zfs create -o mountpoint=legacy -o quota=100G -o compression=zstd \
  #              -o atime=off -o sync=disabled \
  #              -o com.sun:auto-snapshot=false mordor/cache
  #
  # Then after the switch, move the existing cache across (or just delete it;
  # Jellyfin re-extracts on the next play):
  #
  #   systemctl stop jellyfin
  #   mv /srv/data/jellyfin/data/subtitles/* /srv/cache/jellyfin-subtitles/
  #   systemctl start jellyfin
  #
  # The space only comes back to mordor/data's quota (which counts
  # snapshots) once the auto-snapshots holding the old files expire.
  systemd.services.jellyfin.serviceConfig.BindPaths = [
    "/srv/cache/jellyfin-subtitles:/srv/data/jellyfin/data/subtitles"
  ];

  services.radarr = {
    enable = true;
    dataDir = "/srv/data/radarr";
    openFirewall = true;
    settings.server.allowedhosts = arrAllowedHosts "radarr";
  };
  users.users.radarr.extraGroups = ["qbittorrent"];

  services.sonarr = {
    enable = true;
    dataDir = "/srv/data/sonarr";
    openFirewall = true;
    settings.server.allowedhosts = arrAllowedHosts "sonarr";
  };
  users.users.sonarr.extraGroups = ["qbittorrent"];

  services.jackett = {
    enable = true;
    dataDir = "/srv/data/jackett";
    package = pkgs.unstable.jackett;
    openFirewall = true;
  };

  services.prowlarr = {
    enable = true;
    dataDir = "/srv/data/prowlarr";
    package = pkgs.unstable.prowlarr;
    openFirewall = true;
    settings.server.allowedhosts = arrAllowedHosts "prowlarr";
  };
  # Keep Prowlarr's outbound traffic on IPv4 so Cloudflare cookies from byparr
  # are valid. byparr runs on podman's IPv4-only bridge, so it clears the
  # challenge over IPv4 and Cloudflare binds the cf_clearance cookie to that
  # address. Prowlarr then replays the cookie from the host, and its
  # HttpHappyEyeballs sorts IPv6 first, ignoring the gai.conf IPv4 preference in
  # ../configuration.nix. Cloudflare challenges the replay, so 1337x, EZTV and
  # Uindex all failed with "Cloudflare protection detected" even though byparr
  # logged "Done". Checked 2026-12-09: the same cookie and UA got 200 over -4
  # and "Just a moment..." over -6.
  #
  # Blocking non-loopback IPv6 makes each IPv6 connect fail at once with EPERM,
  # and Happy Eyeballs then uses the IPv4 address.
  systemd.services.prowlarr.serviceConfig = {
    IPAddressDeny = "::/0";
    IPAddressAllow = "localhost";
  };
  # The prowlarr module bind-mounts dataDir onto /var/lib/private/prowlarr and
  # also pins it to root:root via tmpfiles, which fights systemd's
  # StateDirectory chown to the DynamicUser: every `systemd-tmpfiles --create`
  # (i.e. every nixos-rebuild switch) hands the dir back to root and the running
  # Prowlarr loses its SQLite DB — 500s on every API call while the unit still
  # looks active, which silently kills Radarr/Sonarr's indexers.
  # Blanking the rule leaves user/group/mode as "-", so tmpfiles still creates
  # the dir when missing but never re-chowns an existing one.
  # https://github.com/NixOS/nixpkgs/issues/549165
  systemd.tmpfiles.settings."10-prowlarr"."/srv/data/prowlarr".d = lib.mkForce {};

  services.bazarr = {
    enable = true;
    openFirewall = true;
  };
  users.users.bazarr.extraGroups = [
    "sonarr"
    "radarr"
  ];

  networking.firewall.allowedUDPPorts = [
    1900
    7359
  ]; # dlna

  users.users.janitorr = {
    uid = 977;
    isSystemUser = true;
    group = "janitorr";
    description = "Janitorr media cleanup";
    home = "/srv/data/janitorr";
    createHome = true;
    # Default system-user homeMode is 0700, which blocks jellyfin (in the
    # janitorr group) from traversing /srv/data/janitorr to register the
    # Leaving Soon virtual folders.
    homeMode = "0750";
    extraGroups = ["sonarr" "radarr"];
  };
  users.groups.janitorr.gid = 968;

  # Jellyfin must be able to traverse /srv/data/janitorr/leaving-soon to
  # register the "Leaving Soon" virtual folders — without group membership the
  # Library/VirtualFolders POST fails with 400 "Error processing request."
  users.users.jellyfin.extraGroups = ["janitorr"];

  systemd.tmpfiles.rules = [
    "d /srv/data/janitorr 0750 janitorr janitorr -"
    "d /srv/data/janitorr/logs 0750 janitorr janitorr -"
    "d /srv/data/janitorr/leaving-soon 0750 janitorr janitorr -"

    # Jellyfin discovers plugins by scanning <dataDir>/plugins/*/ for a meta.json, so a symlink
    # to the store path is enough — no copying, and the plugin version follows the package.
    #
    # L+ replaces whatever is at the path, which is deliberate: it stops a copy installed by hand
    # through the Jellyfin dashboard from silently shadowing the declarative one. Plugin *config*
    # lives in plugins/configurations/, not here, so nothing user-owned is inside this symlink.
    "d /srv/data/jellyfin/plugins 0700 jellyfin jellyfin -"
    "L+ /srv/data/jellyfin/plugins/OIDC-RBAC - - - - ${pkgs.jellyfin-plugin-oidc}/lib/jellyfin-plugin-oidc"

    # Both ends of the subtitle-cache BindPaths above. The target has to
    # exist even when it's empty: after a restore from borg it won't have
    # been backed up. 0700 matches the module's UMask=0077.
    "d /srv/cache/jellyfin-subtitles 0700 jellyfin jellyfin -"
    "d /srv/data/jellyfin/data 0700 jellyfin jellyfin -"
    "d /srv/data/jellyfin/data/subtitles 0700 jellyfin jellyfin -"
  ];

  systemd.services.janitorr = {
    serviceConfig = {
      Type = lib.mkForce "oneshot";
      Restart = lib.mkForce "no";
    };
  };

  systemd.timers.janitorr = {
    description = "Weekly janitorr media cleanup";
    # wantedBy = ["timers.target"];  # enable after janitorr-env.age is created, rekey is run, and dry-run logs verified
    timerConfig = {
      OnCalendar = "Sun 03:00:00";
      Persistent = true;
      Unit = "janitorr.service";
    };
  };

  virtualisation.oci-containers.containers = {
    rarbg = {
      # https://github.com/mgdigital/rarbg-selfhosted
      image = "ghcr.io/mgdigital/rarbg-selfhosted:latest";
      ports = ["3333:3333"];
      volumes = ["/srv/data/rarbg_db.sqlite:/rarbg_db.sqlite"];
      pull = "always";
      serviceName = "rarbg-selfhosted";
    };

    janitorr = {
      image = "ghcr.io/schaka/janitorr:jvm-stable";
      volumes = [
        "${janitorrConfig}:/config/application.yml:ro"
        "/srv/data/janitorr/logs:/logs"
        "/srv/data/janitorr/leaving-soon:/srv/data/janitorr/leaving-soon"
        "/srv/media:/srv/media"
      ];
      environmentFiles = [config.age.secrets."janitorr-env".path];
      user = "${toString config.users.users.janitorr.uid}:${toString config.users.groups.janitorr.gid}";
      pull = "always";
      serviceName = "janitorr";
      autoStart = false;
      extraOptions = [
        "--memory=256m"
        "--userns=host"
        "--network=host"
      ];
    };

    # Byparr: Camoufox-based drop-in FlareSolverr replacement (same :8191/v1 API,
    # so Prowlarr's "FlareSolverr" proxy config needs no change). Swapped in
    # because upstream FlareSolverr timed out on ~73% of Cloudflare challenges
    # despite running a current Chromium (148).
    byparr = {
      image = "ghcr.io/thephaseless/byparr:latest";
      ports = ["127.0.0.1:8191:8191"];
      serviceName = "byparr";
      pull = "always";
      # Camoufox/Firefox needs more than podman's default 64M /dev/shm or it crashes.
      extraOptions = ["--shm-size=1g"];
    };
  };
}
