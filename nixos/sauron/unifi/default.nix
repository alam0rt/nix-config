# UniFi Network controller for the house APs, on the NixOS module rather than
# the old jacobalberty/unifi container (abandoned upstream, stuck on 10.0.162).
# See README.md for the cut-over from the container and how to roll back.
{
  config,
  pkgs,
  ...
}: let
  stateDir = "/var/lib/unifi";

  # Kept from the container so devices adopted there keep informing to
  # http://192.168.1.109:8081/inform, and the UI stays at :8444. 8080 (the
  # module's usual inform port) is taken on sauron anyway.
  ports = {
    http = 8081; # device inform + HTTP redirect
    https = 8444; # web UI / API
    stun = 3478; # udp, device STUN
    discovery = 10001; # udp, L2 device discovery
    speedtest = 6789; # mobile speed test
  };

  # UniFi 9.0+ supports MongoDB up to 8.0. nixpkgs only has 7.0 as a source
  # build (SSPL, so Hydra never caches it — this is why the old native attempt
  # was given up) and mongodb-ce, the upstream binary, which is 8.2 on 26.05.
  # So: mongodb-ce's derivation, pointed at the newest 8.0 tarball. Nothing
  # compiles. sha256 from https://downloads.mongodb.org/full.json.
  mongodb-ce-8_0 = pkgs.mongodb-ce.overrideAttrs (_: rec {
    version = "8.0.40";
    src = pkgs.fetchurl {
      url = "https://fastdl.mongodb.org/linux/mongodb-linux-x86_64-ubuntu2404-${version}.tgz";
      hash = "sha256-7ao8prAu6fSLmA+9Q1tGNwHcJKiBvQcXOSQdSq2vqfo=";
    };
  });
in {
  services.unifi = {
    enable = true;
    # Unstable for security fixes: 26.05 has 10.2.105, which is past
    # CVE-2026-22557 (fixed 10.2.97) but still inside Security Advisory
    # Bulletin 067 (<= 10.4.57, fixed 10.5.67). Unstable has 10.6.x.
    # 11.x is UniFi OS only, so this stays on the 10.x line.
    unifiPackage = pkgs.unstable.unifi;
    # The JDK the package was tested with, not whatever 26.05's module picks.
    jrePackage = config.services.unifi.unifiPackage.jrePackage;
    mongodbPackage = mongodb-ce-8_0;
    # Not openFirewall: it opens 8080 (not our inform port) and the guest
    # portal ports on every interface. See the firewall below.
    openFirewall = false;
  };

  # State on ZFS so borg's /srv/data job backs it up, as the container's did.
  # A fresh directory: the container's /srv/data/unifi is left untouched for
  # rollback. It must exist before the switch (README, step 2); nofail keeps
  # boot going if it does not, and RequiresMountsFor keeps unifi from then
  # starting on the root disk instead.
  fileSystems.${stateDir} = {
    device = "/srv/data/unifi-native";
    fsType = "none";
    options = ["bind" "nofail"];
    depends = ["/srv/data"];
  };

  systemd.services.unifi = {
    unitConfig.RequiresMountsFor = [stateDir];
    # The module has no port options; the controller reads them from
    # system.properties, which it also writes to itself. Set ours before
    # every start so a fresh install (or a backup restore) cannot drift back
    # to 8080/8443.
    preStart = ''
      props=${stateDir}/data/system.properties
      mkdir -p ${stateDir}/data
      touch "$props"
      set_prop() {
        if grep -q "^$1=" "$props"; then
          sed -i "s|^$1=.*|$1=$2|" "$props"
        else
          echo "$1=$2" >> "$props"
        fi
      }
      set_prop unifi.http.port ${toString ports.http}
      set_prop unifi.https.port ${toString ports.https}
      set_prop unifi.stun.port ${toString ports.stun}
    '';
  };

  # LAN only (tailscale0 is already a trusted interface). The container opened
  # these on every interface. eno1 is the live NIC; eno2 is the same LAN on a
  # dark port (see configuration.nix), so open both and moving the cable
  # changes nothing. No 8880/8843: there is no guest portal.
  networking.firewall.interfaces = let
    lan = {
      allowedTCPPorts = [ports.http ports.https ports.speedtest];
      allowedUDPPorts = [ports.stun ports.discovery];
    };
  in {
    eno1 = lan;
    eno2 = lan;
  };
}
