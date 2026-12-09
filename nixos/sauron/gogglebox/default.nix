# gogglebox.iced.cool — one shared "channel" of retro ads/trailers, played back to back.
#
# No streaming server: nginx serves a static page, a schedule (built by
# ./build-schedule.sh into the intros folder) and the clips themselves. Every
# browser reads the server clock from /now and plays whatever the looping
# schedule says is on at that moment, so all viewers see the same thing.
#
# DNS-only on purpose (grey-cloud A record, not the proxied *.iced.cool
# wildcard): Cloudflare's terms bar serving video through its CDN. That also
# means no cloudflare.onlyCloudflare here — clients connect directly.
{...}: let
  intros = "/srv/share/public/intros";
in {
  services.nginx.virtualHosts."gogglebox.iced.cool" = {
    forceSSL = true;
    useACMEHost = "iced.cool"; # the *.iced.cool wildcard cert (DNS-01)
    root = "${./www}";

    # Server clock in epoch seconds (ms precision) — the page syncs to this.
    locations."= /now".extraConfig = ''
      default_type text/plain;
      expires epoch;
      return 200 $msec;
    '';

    locations."= /schedule.json".extraConfig = ''
      alias ${intros}/gogglebox.json;
      expires epoch;
    '';

    # Only browser-playable video files, and no path segment starting with a dot
    # (keeps .work/ and half-downloaded .part.* files out).
    locations."~ ^/media/((?:[^/.][^/]*/)*[^/.][^/]*\\.(?:mp4|m4v|webm))$".extraConfig = ''
      alias ${intros}/$1;
      expires 7d;
    '';
  };
}
