# Shared Cloudflare bits for vhosts that sit behind Cloudflare's proxy.
#
# Plain data, not a module: `import ../nginx/cloudflare.nix`.
#
# Why this exists: sauron's WAN IP is public (tv.samlockart.com and
# murmur.samlockart.com are deliberately DNS-only), so anyone can connect to it
# directly with a proxied vhost's Host header and skip Cloudflare entirely --
# WAF, DDoS protection and any geo rules included. `onlyCloudflare` closes that:
# a request whose TCP peer is not a Cloudflare edge gets a 403.
rec {
  # https://www.cloudflare.com/ips-v4 and /ips-v6, fetched 2026-11-03 and
  # re-checked against the live lists 2026-12-09. If Cloudflare adds a range,
  # requests from edges in it 403 until this is updated.
  ranges = [
    "173.245.48.0/20"
    "103.21.244.0/22"
    "103.22.200.0/22"
    "103.31.4.0/22"
    "141.101.64.0/18"
    "108.162.192.0/18"
    "190.93.240.0/20"
    "188.114.96.0/20"
    "197.234.240.0/22"
    "198.41.128.0/17"
    "162.158.0.0/15"
    "104.16.0.0/13"
    "104.24.0.0/14"
    "172.64.0.0/13"
    "131.0.72.0/22"
    "2400:cb00::/32"
    "2606:4700::/32"
    "2803:f800::/32"
    "2405:b500::/32"
    "2405:8100::/32"
    "2a06:98c0::/29"
    "2c0f:f248::/32"
  ];

  # http-level, so it applies to every vhost, proxied or not.
  #
  # Real visitor address: CF-Connecting-IP is trusted only when the TCP peer is
  # in Cloudflare's ranges (Cloudflare overwrites it on every request), so
  # $remote_addr -- and with it the access log, fail2ban and `limit_req` keys --
  # is the visitor, not whichever edge forwarded the request. A direct client
  # is unaffected: its peer is not a Cloudflare range, so the header is ignored.
  # This used to be in onlyCloudflare only, which left proxied vhosts without it
  # (requests, library, www) logging edges; fail2ban's nginx-botsearch then
  # banned the edges themselves (73 of 193 bans, Nov-Dec 2026), locking real
  # users out of every *.iced.cool site routed through that edge for a day.
  #
  # $from_cloudflare is 1 when the *TCP peer* is a Cloudflare edge. Keyed on
  # $realip_remote_addr, not $remote_addr: the realip module rewrites
  # $remote_addr to the visitor's address before the access phase, so a geo on
  # $remote_addr would judge the visitor and 403 everyone.
  httpConfig = ''
    ${builtins.concatStringsSep "\n" (map (r: "set_real_ip_from ${r};") ranges)}
    real_ip_header CF-Connecting-IP;

    geo $realip_remote_addr $from_cloudflare {
      default 0;
    ${builtins.concatStringsSep "\n" (map (r: "  ${r} 1;") ranges)}
    }
  '';

  # server-level, for a Cloudflare-proxied vhost. Needs httpConfig loaded
  # (which also does the real-IP rewrite). Refuses anyone who connects to the
  # WAN IP directly with this Host header and so skips Cloudflare.
  onlyCloudflare = ''
    if ($from_cloudflare = 0) {
      return 403;
    }
  '';
}
