{
  config,
  lib,
  ...
}: let
  cfg = config.server;
  cloudflare = import ./cloudflare.nix;

  # Assertion: ensure all middleearth vhosts are protected by tailscale auth
  allVhosts = builtins.attrNames config.services.nginx.virtualHosts;
  middleearthVhosts =
    builtins.filter
    (name: lib.hasSuffix ".${cfg.domain}" name)
    allVhosts;
  tailscaleVhosts = config.services.nginx.tailscaleAuth.virtualHosts;
  missingVhosts =
    builtins.filter
    (name: !(builtins.elem name tailscaleVhosts))
    middleearthVhosts;
in {
  assertions = [
    {
      assertion = missingVhosts == [];
      message = ''
        The following ${cfg.domain} virtualHosts are not protected by tailscaleAuth:
          ${lib.concatStringsSep "\n    " missingVhosts}
        Add them to services.nginx.tailscaleAuth.virtualHosts in nginx.nix
      '';
    }
  ];
  networking.firewall = {
    allowedTCPPorts = [
      80
      443
      8080
      8443
    ];
  };

  # accept the EULA
  security.acme.defaults.email = "sam@samlockart.com";
  security.acme.acceptTerms = true;

  age.secrets.cloudflare-api-token.rekeyFile = ./cloudflare-api-token.age;

  security.acme = {
    certs = {
      "${cfg.domain}" = {
        domain = "*.${cfg.domain}";
        group = "nginx";
        dnsProvider = "cloudflare";
        # location of your CLOUDFLARE_DNS_API_TOKEN=[value]
        # https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html#EnvironmentFile=
        environmentFile = config.age.secrets.cloudflare-api-token.path;
      };
      "iced.cool" = {
        domain = "*.iced.cool";
        group = "nginx";
        dnsProvider = "cloudflare";
        webroot = null;
        environmentFile = config.age.secrets.cloudflare-api-token.path;
      };
    };
  };

  ## services
  services.tailscaleAuth = {
    enable = true;
  };

  users.users.nginx.isSystemUser = true;

  services.nginx = {
    enable = true;

    logError = "stderr info";

    tailscaleAuth = {
      enable = true;
      virtualHosts = [
        "jackett.${cfg.domain}"
        "prowlarr.${cfg.domain}"
        "sonarr.${cfg.domain}"
        "radarr.${cfg.domain}"
        "bazarr.${cfg.domain}"
        "open-webui.${cfg.domain}"
        "maubot.${cfg.domain}"
        "sync.${cfg.domain}"
        "transmission.${cfg.domain}"
        "grafana.${cfg.domain}"
        "tv.${cfg.domain}"
        "jellyseerr.${cfg.domain}"
        "tdarr.${cfg.domain}"
        "home-assistant.${cfg.domain}"
        "library.iced.cool"
      ];
    };

    # recommended settings
    recommendedProxySettings = true;
    recommendedTlsSettings = true;
    recommendedGzipSettings = true;
    recommendedOptimisation = true;

    # Large media file serving optimisation:
    # - directio bypasses the page cache for files >4MB, avoiding cache thrashing
    #   when streaming multi-GB video files and letting ZFS ARC do the caching instead.
    # - aio threads offloads disk I/O to a thread pool so nginx workers stay non-blocking.
    # - larger output_buffers reduce the number of syscalls per response for big files.
    appendHttpConfig = ''
      directio 4m;
      aio threads;
      output_buffers 2 1m;

      # HTTP/2 HPACK bomb mitigation (CVE-pending, blog.calif.io/p/codex-discovered-a-hidden-http2-bomb)
      # Caps header count per request — the definitive fix for indexed reference amplification.
      # Requires nginx >=1.29.8; remove if the build fails on an older version.
      max_headers 100;

      # Limit concurrent streams to reduce the amplification window per connection.
      http2_max_concurrent_streams 100;

      # Bound per-request header memory: 4 buffers × 8KB = 32KB ceiling.
      large_client_header_buffers 4 8k;

      # Drop clients that stall during header transmission (window-stall leg of the attack).
      client_header_timeout 10s;

      # Real visitor IP from CF-Connecting-IP (every vhost), and $from_cloudflare
      # for vhosts that use cloudflare.onlyCloudflare.
      ${cloudflare.httpConfig}
    '';

    # Only allow PFS-enabled ciphers with AES256
    sslCiphers = "AES256+EECDH:AES256+EDH:!aNULL";

    # whitelisting
    commonHttpConfig = ''
      # Brute-force / credential-stuffing protection.
      # 5 login attempts per minute per IP; burst of 3 allowed before rejecting.
      limit_req_zone $binary_remote_addr zone=login:10m rate=5r/m;
      limit_req_status 429;

      # Add HSTS header with preloading to HTTPS requests.
      # Adding this header to HTTP requests is discouraged
      map $scheme $hsts_header {
          https   "max-age=31536000; includeSubdomains; preload";
      }
      add_header Strict-Transport-Security $hsts_header;

      # Enable CSP for your services.
      #add_header Content-Security-Policy "script-src 'self'; object-src 'none'; base-uri 'none';" always;

      # Minimize information leaked to other domains
      add_header 'Referrer-Policy' 'origin-when-cross-origin';

      # Disable embedding as a frame
      # breaks jellyfin on webOS
      # https://jellyfin.org/docs/general/networking/nginx/
      # - saml
      # add_header X-Frame-Options DENY;

      # Prevent injection of code in other mime types (XSS Attacks)
      add_header X-Content-Type-Options nosniff;

      # Enable XSS protection of the browser.
      # May be unnecessary when CSP is configured properly (see above)
      add_header X-XSS-Protection "1; mode=block";

      # This might create errors - might be breaking Grafana
      # proxy_cookie_path / "/; secure; HttpOnly; SameSite=strict";
    '';

    # Localhost-only status endpoint for prometheus nginx exporter
    virtualHosts."localhost" = {
      listen = [
        {
          addr = "127.0.0.1";
          port = 80;
        }
        {
          addr = "[::1]";
          port = 80;
        }
      ];
      locations."/nginx_status" = {
        extraConfig = ''
          stub_status on;
          access_log off;
          allow 127.0.0.1;
          allow ::1;
          deny all;
        '';
      };
    };

    virtualHosts."www.iced.cool" = {
      # catch all
      forceSSL = true;
      enableACME = true;
      default = true;
      locations."/" = {
        return = 404;
      };
    };

    virtualHosts."library.iced.cool" = {
      forceSSL = true;
      enableACME = true;
      root = "/srv/share/public/muay_thai_library";
      locations."/" = {
        extraConfig = ''
          autoindex on;
        '';
      };
    };

    # Wildcard vhost: <name>.iced.cool → /srv/share/public/www/<name>/
    # Any directory created in /srv/share/public/www/ is automatically served.
    # *.iced.cool is Cloudflare-proxied, so only Cloudflare edges may connect.
    virtualHosts."wildcard.iced.cool" = {
      serverName = "~^(?<subdomain>.+)\.iced\.cool$";
      forceSSL = true;
      useACMEHost = "iced.cool";
      extraConfig = cloudflare.onlyCloudflare;
      root = "/srv/share/public/www/$subdomain";
      locations."/" = {
        extraConfig = ''
          autoindex on;
          try_files $uri $uri/ =404;
        '';
      };
    };
  };
}
