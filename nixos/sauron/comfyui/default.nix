# comfyui.<domain> — ComfyUI, a node editor for image models, on the tailnet.
#
# The module and the package come from unstable: 26.05 has neither. With
# cudaSupport they are in cache.nixos-cuda.org, so nothing compiles PyTorch.
#
# Models, inputs and outputs live in /srv/share/sam/comfyui: they are large, and
# that way they can be reached over the share. Anyone who can open the page can
# run workflows and write files there, hence tailscaleAuth and loopback only.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}: let
  domain = config.server.domain;
  host = "comfyui.${domain}";
  dataDir = "/srv/comfyui";
in {
  imports = ["${inputs.nixpkgs-unstable}/nixos/modules/services/misc/comfyui.nix"];

  # /srv/share/sam is closed to other users, so the service gets a door of its own.
  fileSystems.${dataDir} = {
    device = "/srv/share/sam/comfyui";
    fsType = "none";
    options = ["bind" "nofail" "x-systemd.before=systemd-tmpfiles-setup.service"];
    depends = ["/srv/share/sam"];
  };
  # The module wants 0700 comfyui:comfyui; sam should be able to add models and
  # fetch pictures.
  systemd.tmpfiles.settings."10-comfyui".${dataDir}.d = lib.mkForce {
    user = "comfyui";
    group = "sam";
    mode = "2775";
  };

  services.comfyui = {
    enable = true;
    package = pkgs.unstable.comfyui; # cudaSupport=true via overlay
    inherit dataDir;
    listen = ["127.0.0.1"];
    # No nodes that send pictures to paid services.
    extraArgs = ["--disable-api-nodes"];
  };

  systemd.services.comfyui = {
    unitConfig.RequiresMountsFor = [dataDir];
    environment = {
      # The A1000. The T1000 overheats under steady load (91 °C in minutes) and
      # its half precision gives broken pictures.
      CUDA_DEVICE_ORDER = "PCI_BUS_ID";
      CUDA_VISIBLE_DEVICES = "1";
    };
    serviceConfig = {
      SupplementaryGroups = ["sam"];
      UMask = "0002";
      MemoryMax = "24G"; # models wait in RAM between runs
    };
  };

  services.nginx = {
    tailscaleAuth.virtualHosts = [host];
    virtualHosts.${host} = {
      forceSSL = true;
      useACMEHost = domain;
      locations."/" = {
        proxyPass = "http://127.0.0.1:${toString config.services.comfyui.port}";
        proxyWebsockets = true;
        extraConfig = ''
          client_max_body_size 200m;
          proxy_read_timeout 1h;
        '';
      };
    };
  };
}
