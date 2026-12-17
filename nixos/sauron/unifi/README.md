# UniFi Network controller

Manages the two house APs, `palantir` (f4:92:bf:0b:e5:d5) and `mirkwood`
(60:22:32:3b:c7:18). It runs as NixOS's `services.unifi` (`unifi.service`),
not the `jacobalberty/unifi` container it replaced. That image stopped being
updated in December 2025 and was left on 10.0.162, which is open to
CVE-2026-22557 (CVSS 10, fixed in 10.1.89 and 10.2.97).

| What            | Where                                                        |
| --------------- | ------------------------------------------------------------ |
| Package         | `pkgs.unstable.unifi` (10.6.x)                               |
| Database        | MongoDB 8.0 binary (`mongodb-ce` pinned to 8.0.40)           |
| State           | `/srv/data/unifi-native`, bind-mounted on `/var/lib/unifi`   |
| Logs            | `/var/log/unifi`                                             |
| Web UI          | `https://192.168.1.109:8444`                                 |
| Device inform   | `http://192.168.1.109:8081/inform`                           |
| Old container   | `/srv/data/unifi` (left as it was, for rollback)             |

## Why these choices

- **Unstable, not 26.05.** 26.05 has 10.2.105, which fixes CVE-2026-22557 but
  is still affected by Security Advisory Bulletin 067 (10.4.57 and earlier,
  fixed in 10.5.67). Unstable has 10.6.x. 11.x needs UniFi OS 6.0 and
  replaces MongoDB with PostgreSQL, so a self-hosted install stays on 10.x.
- **MongoDB 8.0 binary.** UniFi Network 9.0 and newer supports MongoDB up to
  8.0, according to the release notes. nixpkgs has only a source build of
  7.0, which Hydra never caches because the SSPL is unfree, and `mongodb-ce`,
  which is 8.2 on 26.05. The module therefore uses `mongodb-ce`'s derivation
  with the 8.0.40 tarball, so nothing compiles. To update it, take the newest
  `8.0.x` from <https://downloads.mongodb.org/full.json> (target
  `ubuntu2404`, x86_64) and set `version` and `hash`.
- **Same ports as the container.** The container ran with
  `UNIFI_HTTP_PORT=8081` and `UNIFI_HTTPS_PORT=8444`, and the APs were
  adopted against that inform port. The module has no port options, so
  `preStart` writes `unifi.http.port`, `unifi.https.port` and
  `unifi.stun.port` into `data/system.properties` before every start. 8080,
  the module's usual inform port, is taken on sauron.
- **LAN-only firewall.** 8081 and 8444 (TCP), 6789 (TCP, speed test), 3478
  (UDP, STUN) and 10001 (UDP, discovery) are open on eno1 and eno2 only.
  tailscale0 is already trusted. `openFirewall` is off because it would open
  8080 and the guest-portal ports everywhere.

## Cut-over runbook

Expect about 15 minutes. The Wi-Fi keeps working the whole time: APs
carry on with their last configuration while the controller is away.

1. **Take a backup in the old UI.** At `https://192.168.1.109:8444`, go to
   Settings → System → Backups (on older layouts it is Settings → System →
   Backup), choose *Download Backup* or *Backup Now*, and save the `.unf`
   file to the laptop. Its name includes the version, e.g. `10.0.162`. Before
   leaving, make a note of these two settings:
   - Settings → System → Advanced → **Inform Host** (override). Inside a
     container the controller only knows its own container IP, so this was
     almost certainly set to `192.168.1.109` for the APs to work at all.
     The restore keeps the setting, and natively that address is correct
     anyway.
   - Settings → System → Advanced → **Device SSH Authentication** (username
     and password). You need these if an AP must be re-pointed by hand.

   As a fallback, the container's last automatic backup is in
   `/srv/data/unifi/data/backup/autobackup/`.

2. **Create the new state directory** and move the 2023 leftover out of the
   way. `/var/lib/unifi` still holds a 2023 attempt at the native module, and
   the bind mount would hide it:

   ```bash
   sudo install -d -m 0700 -o unifi -g unifi /srv/data/unifi-native
   sudo mv /var/lib/unifi /var/lib/unifi.2023-stale
   ```

3. **Switch.** The switch stops `podman-unifi.service` because it is no
   longer in the config, mounts `/var/lib/unifi`, and starts `unifi.service`:

   ```bash
   sudo nixos-rebuild switch --flake .#sauron
   systemctl status unifi.service
   findmnt /var/lib/unifi                      # mordor/data[/unifi-native]
   ss -tlnp | grep -E ':(8081|8444)\b'         # java on both
   curl -sk https://192.168.1.109:8444/status  # "server_version":"10.6.…"
   ```

   If `ss` shows 8080 and 8443 instead, `system.properties` was not
   applied. Run `sudo systemctl restart unifi` and check `ss` again.

4. **Restore.** Open `https://192.168.1.109:8444`. The setup wizard is
   showing because the database is fresh. Do not create a new site: choose
   **Restore Server from a Backup** and upload the `.unf` from step 1. The
   controller restarts itself and you then sign in with the old admin
   account.

   Restoring a backup from an older version into a newer one (10.0.162 into
   10.6.x) is the usual direction: the newer controller migrates the
   database on startup. Ubiquiti treats it as supported and fixes bugs in it.
   For example, the 11.0.103 notes say "Fixed an issue that prevented
   restoring backups from versions 9.0.120 and 9.0.122" (releases feed:
   <https://community.ui.com/rss/releases/UniFi%20Network%20Controller/e6712595-81bb-4829-8e42-9e2630fabcfe>;
   backup guide: <https://help.ui.com/hc/en-us/articles/360008976393>).
   Restoring into an *older* version is the direction that fails.

   After the restore, run `sudo systemctl restart unifi` once more. This lets
   `preStart` re-apply the ports in case the backup carried its own. Then
   repeat the `ss` check from step 3.

5. **Check that the devices reconnect.** In Devices, both APs should show
   *Online* within a minute or two. They inform every few seconds.

   ```bash
   journalctl -u unifi -f                       # controller
   tail -f /var/log/unifi/server.log            # look for inform from .182 / .126
   ```

   If an AP stays *Offline* or *Adopting*, SSH into it with the device
   credentials from step 1 and point it at the controller again:

   ```bash
   ssh <device-user>@192.168.1.182            # palantir; mirkwood is .126
   set-inform http://192.168.1.109:8081/inform
   ```

   An AP that the restore did not know about (`Pending Adoption`) can be
   adopted from the UI as usual.

6. **Afterwards.** Under Settings → System → Backups, check that automatic
   backups are on. They are written to
   `/srv/data/unifi-native/data/backup/autobackup/` and borg picks them up.
   After a week without problems, remove the old state and image:

   ```bash
   sudo rm -rf /var/lib/unifi.2023-stale /srv/data/unifi
   sudo podman rmi docker.io/jacobalberty/unifi
   ```

## Rollback

The container's data in `/srv/data/unifi` was stopped cleanly and has not
been touched since, so rolling back means running it again:

```bash
sudo systemctl stop unifi.service
git revert <this commit>   # or check out the previous commit
sudo nixos-rebuild switch --flake .#sauron   # starts podman-unifi again
```

The container listens on the same 8081/8444, so the APs go back to it
without `set-inform`. Settings changed in the new controller in the meantime
are lost. If an AP took new firmware from the new controller, that is
harmless: it still informs the old one.
If the rollback switch fails because the mount is busy, run
`sudo umount /var/lib/unifi` first.

## Known gaps

- UDP 1900 (making the controller discoverable on the L2 network) is already
  held on sauron by other SSDP listeners. The controller may log a bind error
  for it. That feature is only for finding the controller from the UniFi
  app, and APs do not need it.
- MongoDB 8.0 runs inside the module's systemd sandbox
  (`ProtectSystem=strict`, `PrivateUsers`, `SystemCallFilter=@system-service`),
  and nixpkgs' own test only covers its default MongoDB 7.0. If `mongod`
  will not start, look in `/var/log/unifi/mongod.log`.
