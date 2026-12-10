# muay.iced.cool — a browse-and-watch page for the Muay Thai Library
# (Patreon/YouTube downloads synced into /srv/share/public/muay_thai_library
# by /srv/share/public/muay_thai_library.sh, i.e. yt-dlp).
#
# No build step and no index file: the page (/srv/share/public/www/muay,
# edited in place, not in this repo) fetches nginx's JSON autoindex of the
# library from /media/, so a new download shows up on the next page load.
# Titles, episode numbers and durations are parsed from yt-dlp's
# "%(title)s [%(id)s].%(ext)s" filenames client-side.
#
# This explicit server_name takes precedence over the proxied wildcard vhost
# in ../nginx. It is DNS-only (grey-cloud A record), like gogglebox: serving
# hours of video through Cloudflare's proxy is against their terms, so there
# is no cloudflare.onlyCloudflare here either.
{...}: let
  library = "/srv/share/public/muay_thai_library";
in {
  services.nginx.virtualHosts."muay.iced.cool" = {
    forceSSL = true;
    useACMEHost = "iced.cool"; # the *.iced.cool wildcard cert (DNS-01)
    root = "/srv/share/public/www/muay";

    # The library listing, as JSON. autoindex already hides dotfiles
    # (.cache/, AppleDouble ._ files); the page filters the rest.
    locations."= /media/".extraConfig = ''
      alias ${library}/;
      autoindex on;
      autoindex_format json;
      expires epoch;
    '';

    # Only playable media, and no path segment starting with a dot. Seeking
    # in these multi-GB files is plain HTTP range requests.
    locations."~ ^/media/([^/.][^/]*\\.(?:mp4|m4v|webm|mkv|mp3|m4a|opus))$".extraConfig = ''
      alias ${library}/$1;
      expires 7d;
    '';
  };
}
