# radar.iced.cool — the Bureau of Meteorology's old radar loops, for browsers
# and for `curl https://radar.iced.cool` (github.com/alam0rt/bomradar).
#
# bomradar.service keeps no state: it fetches from the Bureau's public FTP
# server when somebody asks and caches in memory. nginx only proxies to it.
#
# Under the Cloudflare-proxied *.iced.cool wildcard like the other plain pages,
# so it gets onlyCloudflare; this explicit server_name beats the wildcard vhost.
{
  lib,
  pkgs,
  ...
}: let
  address = "127.0.0.1:8023";
in {
  systemd.services.bomradar = {
    description = "BoM radar loops for radar.iced.cool";
    wantedBy = ["multi-user.target"];
    wants = ["network-online.target"];
    after = ["network-online.target"];
    serviceConfig = {
      ExecStart = "${lib.getExe pkgs.bomradar} -addr ${address} -wmts https://api.bom.gov.au/apikey/v1";
      Restart = "on-failure";
      RestartSec = "5s";

      # Strangers can ask for images to be drawn, so cap what that can cost.
      MemoryMax = "512M";
      CPUQuota = "200%";

      DynamicUser = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      NoNewPrivileges = true;
      CapabilityBoundingSet = "";
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      ProtectClock = true;
      ProtectHostname = true;
      RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = ["@system-service" "~@privileged"];
    };
  };

  services.nginx.virtualHosts."radar.iced.cool" = {
    forceSSL = true;
    useACMEHost = "iced.cool"; # the *.iced.cool wildcard cert (DNS-01)
    # No add_header: that would drop the http-level ones (see ../guide).
    extraConfig = (import ../nginx/cloudflare.nix).onlyCloudflare;
    locations."/" = {
      proxyPass = "http://${address}";
      # `curl -N …/?loop` animates for as long as the client listens.
      extraConfig = ''
        proxy_buffering off;
      '';
    };
  };
}
