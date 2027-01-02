{
  config,
  pkgs,
  ...
}: let
  domain = config.server.domain;
  host = "opencode.${domain}";
  package = pkgs.unstable.opencode;
in {
  users.users.sam.linger = true;
  environment.systemPackages = [package];

  # Personal coding session with sam's permissions. Keep OpenCode authentication
  # behind tailnet auth since several people have access to Sauron's HTTPS port.
  systemd.user.services.opencode-sauron = {
    description = "OpenCode on Sauron";
    wantedBy = ["default.target"];
    unitConfig.ConditionUser = "sam";
    environment = {
      OPENCODE_CONFIG = toString (pkgs.writeText "sauron-opencode.json" (builtins.readFile ./opencode.json));
      OPENCODE_DISABLE_MODELS_FETCH = "true";
      OPENCODE_DISABLE_AUTOUPDATE = "true";
    };
    serviceConfig = {
      EnvironmentFile = "%h/.local/state/opencode.env";
      WorkingDirectory = "%h/projects/opencode";
      ExecStart = "${package}/bin/opencode serve --hostname 127.0.0.1 --port 4096";
      Restart = "on-failure";
      RestartSec = 5;
      UMask = "0077";
      NoNewPrivileges = true;
      StandardOutput = "null";
    };
  };

  services.nginx = {
    tailscaleAuth.virtualHosts = [host];
    virtualHosts.${host} = {
      forceSSL = true;
      useACMEHost = domain;
      locations."/" = {
        proxyPass = "http://127.0.0.1:4096";
        proxyWebsockets = true;
        extraConfig = ''
          proxy_buffering off;
          proxy_read_timeout 1h;
          client_max_body_size 32m;
        '';
      };
    };
  };
}
