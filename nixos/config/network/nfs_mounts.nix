{pkgs, ...}: let
  # sauron's LAN address, not its name: with tailscale up, MagicDNS resolves
  # "sauron" to its tailnet IP, and the mount then hangs whenever tailscale drops.
  server = "192.168.1.109";
in {
  fileSystems."/mnt/share/sam" = {
    device = "${server}:/srv/share/sam";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
    ];
  };

  fileSystems."/mnt/share/public" = {
    device = "${server}:/srv/share/public";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
    ];
  };

  fileSystems."/mnt/media/downloads" = {
    device = "${server}:/srv/media/downloads";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
    ];
  };

  fileSystems."/mnt/media/tv" = {
    device = "${server}:/srv/media/tv";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
    ];
  };

  fileSystems."/mnt/media/movies" = {
    device = "${server}:/srv/media/movies";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
    ];
  };
}
