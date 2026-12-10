# guide.iced.cool — a retro cable "program guide" of what's coming to Jellyfin.
#
# program-guide.service (hourly) asks Sonarr and Radarr for their calendars
# (yesterday to four weeks out) and Seerr for its requests, and writes a slim
# /var/lib/program-guide/listings.json (./build-listings.sh). nginx serves that
# next to a static page (./www) that renders it as a scrolling channel guide.
#
# Under the Cloudflare-proxied *.iced.cool wildcard like the other plain pages,
# so it gets onlyCloudflare; this explicit server_name beats the wildcard vhost.
# Visible from Australia only (CF-IPCountry check below): it shows what the
# *arrs are watching for and what is already on Jellyfin.
# Posters are hotlinked from TheTVDB/TMDB, as Sonarr/Radarr's remoteUrl gives them.
{
  config,
  pkgs,
  ...
}: let
  stateDir = "/var/lib/program-guide";

  build = pkgs.writeShellApplication {
    name = "program-guide-build";
    runtimeInputs = with pkgs; [coreutils curl jq];
    text = builtins.readFile ./build-listings.sh;
  };
in {
  users.users.program-guide = {
    isSystemUser = true;
    group = "program-guide";
  };
  users.groups.program-guide = {};

  systemd.services.program-guide = {
    description = "Build guide.iced.cool listings from Sonarr, Radarr and Seerr";
    after = ["sonarr.service" "radarr.service" "seerr.service"];
    environment = {
      SONARR_URL = "http://127.0.0.1:${toString config.services.sonarr.settings.server.port}";
      RADARR_URL = "http://127.0.0.1:${toString config.services.radarr.settings.server.port}";
      SEERR_URL = "http://127.0.0.1:${toString config.services.seerr.port}";
      OUT = "${stateDir}/listings.json";
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${build}/bin/program-guide-build";
      User = "program-guide";
      Group = "program-guide";
      # 0755 so nginx can read listings.json.
      StateDirectory = "program-guide";
      StateDirectoryMode = "0755";
      # systemd copies these in as root, so the API keys can stay owned by
      # recyclarr and Seerr's DynamicUser state stays private. Seerr keeps its
      # API key only in settings.json; the script reads .main.apiKey from it.
      LoadCredential = [
        "sonarr-api-key:${config.age.secrets."sonarr-api-key".path}"
        "radarr-api-key:${config.age.secrets."radarr-api-key".path}"
        "seerr-settings:/var/lib/jellyseerr/config/settings.json"
      ];

      # It only ever talks to the three local APIs.
      IPAddressAllow = "localhost";
      IPAddressDeny = "any";
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
      PrivateDevices = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
      RestrictNamespaces = true;
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native";
    };
  };

  systemd.timers.program-guide = {
    wantedBy = ["timers.target"];
    timerConfig = {
      OnBootSec = "5min";
      OnCalendar = "hourly";
      RandomizedDelaySec = "5min";
      Persistent = true;
    };
  };

  services.nginx.virtualHosts."guide.iced.cool" = {
    forceSSL = true;
    useACMEHost = "iced.cool"; # the *.iced.cool wildcard cert (DNS-01)
    # Any add_header here replaces ALL the http-level ones (../nginx commonHttpConfig)
    # for this server, so every one of them is restated; gixy fails the build
    # if one is missing. The page renders third-party
    # metadata, hence a CSP: own scripts/styles only, posters from TVDB/TMDB.
    extraConfig =
      (import ../nginx/cloudflare.nix).onlyCloudflare
      + ''
        # Australia only. CF-IPCountry is set by Cloudflare (zone setting
        # ip_geolocation, on), and onlyCloudflare above has already refused
        # anyone who could forge it by connecting directly. Tor (T1) and
        # unknown (XX) fail this too.
        if ($http_cf_ipcountry != "AU") {
          return 403;
        }

        add_header Strict-Transport-Security $hsts_header;
        add_header Referrer-Policy no-referrer;
        add_header X-Content-Type-Options nosniff;
        add_header X-XSS-Protection "1; mode=block";
        add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' https://artworks.thetvdb.com https://image.tmdb.org; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
      '';
    root = "${./www}";

    # `expires`, not add_header, so the server's headers above still apply.
    locations."= /listings.json".extraConfig = ''
      alias ${stateDir}/listings.json;
      expires epoch;
    '';
  };
}
