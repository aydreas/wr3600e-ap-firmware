# Image design and safety rules

How the AP image is put together on the WR hardware, and the rules that keep
it from bricking or cutting its own management path. The platform facts are
in `hardware.md`; the feature behaviour is in `features.md`; flashing and
recovery steps are in `flashing.md`.

## Safety rules (read before changing anything)

These are non-negotiable; breaking one can reset or wedge the unit or cut
its management path.

- **Never run `/etc/init.d/network restart` or `/sbin/wifi` from a shell.**
  The vendor `/sbin/wifi` with no args tears every VAP down and rebuilds the
  stack (about 100 s without any SSID) and can wedge the unit. UI changes go
  through the apply contract below: `/sbin/wifi` runs only from
  `ap-wifi-apply` (the ucitrack command of a Wi-Fi save, after its config
  check) and from the vendor Wi-Fi Schedule's cron jobs.
- **Never run `wl` on the mesh VAPs `wl0.3` / `wl1.3`.** `wl bss down` on a
  mesh BSS hangs the Wi-Fi stack and trips the 30 s hardware watchdog. The
  mesh VAPs stay down (`disabled=1`) and are never touched. `wl bss
  down/up` on the ordinary AP VAPs is safe; nothing in the image uses it.
- **`bridge-nf-call-custom` must stay 0.** Setting it to 1 (which the vendor
  nft-qos and the local captive portal both need) breaks forwarding through
  the bridge: Wi-Fi clients get an address but no internet, and a fresh
  DHCP lease for the AP gets no offer, while traffic to the AP itself can
  keep working. `rc.local` forces it to 0 at every boot.
- **Hardware VLANs on the external switch are not viable.** PVID/PBVLAN/
  802.1Q settings on switch unit 1 read back correctly, but the hardware
  does not forward the untagged management path, which cuts management.
  All VLANs are software (Linux bridges + VLAN netdevs) on the
  all-softswitch path; see `hardware.md` §4.4.
- **The settings overlay is the vendor's, on `rootfs_data`, and only
  this image's files live on it.** The vendor `mount_root` (fstools) mounts
  `rootfs_data` (UBI 15, shared by both A/B slots and the stock firmware)
  as the overlay. Before it runs, the preinit (`ap-overlay.sh`) prepares
  the volume: the same build keeps everything, a new build keeps only the
  settings list (`AP_OV_KEEP`), an overlay no build of this image wrote is
  cleared, so files of another image never shadow this one. A
  configuration restore unpacks image files too (`rc.local`, `inittab`,
  ...), so after a restore the build record names no build and the next
  boot keeps only the settings, as after a firmware update. Returning to
  the stock firmware includes a reset of `rootfs_data` (`flash-custom.sh`
  without `--keep-config`).
- **The preinit can only fall back, never stop.** Every failure on the way
  to the flash overlay (no single dynamic `rootfs_data` above the slot ids,
  a volume that does not mount or stays mounted, a failed keep copy,
  `mount_root` without a flash overlay) ends in the RAM overlay with the
  reason in the kernel log and `/tmp/ap-overlay.state`; only a failing RAM
  overlay reboots. The preinit code mounts nothing but `rootfs_data` and
  debugfs, writes only inside `rootfs_data`, and never creates, removes or
  resizes a volume; the build refuses it otherwise. A committed slot does
  not fall back by itself, so test a change here on a `--once` boot (both
  the flash and the RAM path) before committing the slot.
- **The boot escape:** a reset press in the 3 s window before the overlay
  mount (red internet LED blinking fast) boots on the RAM overlay and
  leaves `rootfs_data` untouched. debugfs is mounted only for the GPIO39
  read. Never a hold from power-on: U-Boot takes 3 s as its TFTP recovery.
- **Factory data, licenses and the boot state are never touched; the
  reset may delete the NVRAM working copies in `/data`.** `/data` (UBI 10:
  calibration, licenses, Wi-Fi NVRAM) is mounted read-write by the vendor
  and written by the vendor NVRAM code. The vendor reset (`firstboot`, run
  by `preset restore`) is allowed: `jffs2reset -y` (vendor fstools, only
  `rootfs_data`) and the removal of `/data/.user_nvram.setting`,
  `/data/psi*` and `/data/.kernel_nvram.setting`, which `hndnvram.sh`
  rebuilds at the next boot from the board NVRAM and
  `/etc/wlan/user_nvram.setting`. `preset defaults` re-runs the first-boot
  defaults over the config and writes no mtd (the WR has no `backup`
  partition). Nothing deletes anything else in `/data`, the factory data
  (`bdinfo`) or the boot state. `sysupgrade` refuses to flash and passes
  only `-b`/`-r` (backup, restore) to the vendor script; `autoupgrade`
  refuses to run.
- **The vendor `recovery_overlay` is not in the image.**
  `S96recovery_overlay` deletes and recreates `rootfs_data` with
  `ubimkvol -m` (every free eraseblock, which leaves no room for the next
  A/B flash) and reboots whenever `/overlay/.fs_state` is not ready. That
  is true on every RAM-overlay boot, so it would turn the boot escape into
  a wipe and a reboot. fstools itself clears an overlay that never reached
  the ready state.
- **Flash one slot at a time, one-shot, then commit.** The running committed
  slot is the fallback; a new image is armed `--once` and committed only
  after it verifies. A power cycle returns to the safe slot.
- **The reset is the vendor's.** The button handler is the vendor's
  `/etc/reset` with a prologue for the boot gate, the LED hold and the RAM
  boot. A hold of 2 s or longer, then release, runs `preset restore &&
  reboot` (without an mtd `backup` partition or `/etc/backup.bin` that is
  `firstboot`); 60 s or longer runs `jffs2reset -y && reboot` unless
  `system.board.firstboot` is 0 (the page that sets it is blocked). The
  Reset page runs `preset restore` too. `jffs2reset` deletes the files of
  the live overlay and marks it pending; the next preinit finds no build
  record and fstools clears whatever is left. Without the flash overlay (a
  RAM boot) `jffs2reset` cannot erase the unmounted UBI volume, so the
  button runs `ap-reset` instead: `ubiupdatevol -t` on the one dynamic
  volume named exactly `rootfs_data`, the same three NVRAM files, reboot.
  Presses before the boot finished do not count, so a press held over from
  the boot escape window never resets.
- **SSH is the vendor dropbear init, key logins only.** dropbear always
  runs with `-s`, so the per-unit root password (console only) never opens
  SSH, whatever the config says. Only an `--ssh-key` build carries a root
  authorized key in the rootfs. Host keys and the SSH page are in
  `features.md` ("SSH").

## Image composition

The image is the AP 2.5.11 rootfs and the **AP 2.5.11 kernel** with the WR
R82 device tree and the WR `R82/3lans1wan` board DB copied in; nothing else
from the WR userland. `image/bootfs.py` swaps the AP kernel into the stock WR
bootfs FIT (only the kernel size/sha256 and DTB offset header cells change;
with the WR kernel the output is byte-identical to the stock bootfs), so the
AP modules run on the kernel they were built for. U-Boot checks only the
per-image sha256 hashes in that FIT; the RSA signature covers the outer
upgrade image, which the A/B flash bypasses. `image/build.sh --kernel wr`
keeps the stock WR bootfs. The build unpacks the vendor rootfs fresh from
the pinned AP sysupgrade image, so only the vendor's files and the
features' changes reach the image; the vendor device node `/dev/console`
goes in as a SquashFS pseudo file. On top of that:

- `lib/preinit/80_mount_root` calls `ap_overlay_root`
  (`/lib/functions/ap-overlay.sh`): the boot escape window, the per-build
  preparation of `rootfs_data`, then the vendor `mount_root`, with the RAM
  overlay (`ramoverlay`) as the fallback. `sbin/mount_root` is the vendor
  fstools binary (`mount_root done` at S95 marks the overlay ready).
  The build writes `/etc/ap_build` and `/etc/ap_build_stamp` (a hash of the
  tree's contents); the pair, recorded in `/overlay/.ap_build`, decides
  whether a boot is the first of a new build.
- The AP first-boot defaults are neutralised where they break the WR: the
  `99_oem` NVRAM copy is a no-op (the WR NVRAM is kept), and the vendor
  wan/apmode/WAN-detect hotplugs and services are stripped out. The vendor
  `11_fix_passwd` stays: root gets the per-unit password from the factory
  data and the console asks for it (SSH is key-only, so nothing here uses
  it). The time zone is the vendor's (`CET-1` for DE units, `PST8`
  otherwise, and the first web login sets the browser's zone). `cmagent`
  (cloud) and the setup wizard stay off; the many unused services (dnsmasq,
  odhcpd, firewall, nft-qos, portal, …) are not started.
- **First boot is the vendor's.** Nothing unit-specific is in the image:
  the vendor `30_wlan` names the SSIDs `Cudy-<last four MAC digits>` and
  keys them with the factory PIN from `bdinfo` (`psk2psk3`), and the vendor
  `99_fixwan` sets the LAN MAC from the factory data. The AP's first-boot
  `99_oem` would open the main and MLO SSIDs (`encryption none`); the image
  drops that override, so the unit keeps its factory key as the stock WR
  firmware does. The hidden mesh backhaul VAPs stay off (see the safety
  rules) and WPS is removed; every other wireless option is the vendor
  default.
- **No admin password ships.** `luci.sauth.defpasswd=1` and a per-boot
  random salt come from the vendor defaults, so the first visit to the web
  UI shows the vendor "Create an administrator password" form (it posts to
  the LuCI root because the setup wizard is off); see `features.md`
  ("First access").
- **The shown version is marked as modified.** `/etc/rom_version` (Status
  page, footer) becomes `<vendor version>-mod-<build id>`, and the OpenWrt
  revision (`DISTRIB_REVISION`, `BUILD_ID`; the dashboard's "2.5.11-mod DE")
  becomes `<vendor revision>-mod`. The region next to it comes from the
  factory data (`bdinfo country`) and is untouched.
- The image's first-boot defaults (`/etc/uci-defaults/99_zz_<feature>`)
  run after every numbered vendor default; `rc.local` and the host-key
  creation are in the rootfs. They run on the first boot of every
  new build, over the kept settings, so each of them must leave a user's
  setting alone (the network config is generated from `lanports`,
  `lansettings` and the SSIDs' VLANs at every boot anyway). The vendor
  `preset defaults` (after a restore) runs them again with `sed` and `mv`
  defined as no-op shell functions, so they use `awk`.

## Topology: a single AP bridge

- `network.lan` is one bridge (`br-lan`) over all four Ethernet ports
  (`eth2 eth1 eth0 eth3`) plus the main/native SSIDs, with the factory base
  MAC.
- Management comes from the upstream DHCP as `network.lan_dhcp`, a
  **non-wan** `@lan` alias with `proto dhcp`, so the lease arrives on
  `br-lan`. There is no `network.wan`. In this default DHCP mode the LAN has
  no static address of its own; Static mode (LAN page) defaults to the
  vendor address `192.168.10.254`.
- **DHCP fallback.** `ap-netgen` also writes `network.fallback`, a static
  alias with `192.168.10.254/24` on the same bridge as the DHCP interface
  (`@lan`, or `@vlan<VID>` with the management VLAN), with `auto 0` so
  netifd never raises it on its own. `/usr/sbin/ap-fallback` (a procd
  service, S99) polls the DHCP interface every 5 s: after 60 s without an
  IPv4 lease it calls `ubus call network.interface.fallback up`, and once a
  lease is there it calls `... down`. The iface hotplug runs the same check
  on every ifup, so a new lease drops the alias at once. Only netifd's own
  interface calls are used, so netifd owns the address and never fights it;
  the DHCP interface and the bridge are not touched and there is no restart
  or reload. Several unconfigured units on one network without DHCP would
  all claim `.254`: set them up one at a time. A test can fake a missing
  lease without touching it: `/tmp/ap-fallback.nolease` holding an uptime
  in seconds counts as "no lease" until then and is removed afterwards.
- **netifd alone owns the bridge addresses.** The vendor
  `/lib/netifd/dhcp.script` flushes `br-lan` whenever its first address
  differs from the lease or `network.lan.ipaddr`; on a live DHCP/static
  switch the old lease and the new address coexist briefly, and the flush
  would drop netifd's default route. The image removes both flushes. The
  kernel would still delete the new address together with the old one
  (both are in one subnet, and removing a primary address takes its
  secondaries along), so `promote_secondaries` is on (the vendor leaves it
  off). `ap-net-apply` also re-adds a default route netifd reports but the
  kernel lacks.
- The vendor WAN path, WAN detection and the `08-wan-detect` / `30-apmode`
  hotplugs are removed: the vendor AP-mode cleanup and its Wi-Fi reloads
  destabilise the Wi-Fi and can reset the unit. The firewall is off (pure
  AP).
- `rc.local` does only the safe, idempotent fixups at boot: the external
  switch LAN/softswitch marking, `bridge-nf-call-custom=0`, the
  DHCP-server guard (no DHCP server is ever served). It never calls `wl`.
- All four ports are one L2, so any port can be the uplink; there is no
  per-port WAN/LAN policy by default.

## VLANs: software bridges only

- One generator, `/usr/sbin/ap-netgen`, writes the whole wired network
  config and each SSID's network from three sources: `lanports` (port PVID
  and tagged VLANs), `lansettings` (address mode, management VLAN) and the
  numeric per-SSID VLAN field (`wireless.<vap>.vlan`, the UI source). An
  SSID's VLAN empty/0 means `br-lan`; 10–4094 means a `network.vlan<VID>`
  Linux bridge over `eth3.<VID>`, and the VAP's `network` is set to
  `vlan<VID>`. The vendor `vlan`/cvlan service stays off.
- The LAN-ports editor shares the same `network.vlan<VID>` bridges: a port
  is an untagged member (access / PVID) or carries `ethN.<VID>` (trunk). A
  VLAN SSID reaches a wired port only when that port is access/PVID or
  trunk/tagged for the same VID.
- A `network.vlan<VID>` bridge lives while a port (PVID or trunk tag), an
  SSID (enabled or disabled), the management VLAN or another interface's
  `@vlan<VID>` alias uses it. The generator gives every VLAN in use a
  bridge with its uplink member (`eth3.<VID>`, or `eth3` itself when the
  WAN PVID is that VLAN) and every port that carries it, and removes the
  others in the same pass, so the next netifd reload drops a removed bridge
  with its `eth3.<VID>`. Members that are not wired ports (a Wi-Fi BSS)
  stay in their bridge.
- The generator checks every input before it writes anything: one invalid
  value (a port, the address, the management VLAN, an SSID's VLAN) or a
  missing config changes nothing at all, so a half-applied network never
  exists. It writes only the options that differ and commits a config only
  when it changed, so an unchanged run writes no flash. It runs at S17,
  before netifd (S20), from the Wi-Fi apply and from the Port VLAN and LAN
  page saves.
- VLAN SSIDs have no DHCP/L3 on the AP (static clients) unless the upstream
  router serves that VLAN over the trunk. SSID isolation is inherent only
  when the SSID has its own bridge; there is no safe generic same-bridge
  isolation without the bridge netfilter hook, so that option is a
  dedicated-VLAN feature, not a same-bridge checkbox.

## Apply contract

Save & Apply runs the vendor reload path for the configs that are safe to
reload here; the network configs apply through our own generators:

- The Save & Apply view (`apply_xhr.htm`, used by every CBI page and by the
  SSID add/edit, enable and remove actions) starts `luci-reload` for the
  saved configs and the configs ucitrack lists as affected, detached
  (`start-stop-daemon -b`), like the vendor `servicectl/restart` route,
  which stays blocked; the view polls nothing. The UI reports the vendor
  "Configuration saved.". A saved change lasts across reboots.
- `luci-reload` reloads each config through ucitrack, one call at a time
  (its lock), and skips the network/dhcp/odhcpd/firewall/qos/upnp/ddns
  configs, whose reload restarts the network or starts daemons this AP does
  not run. An init is reloaded only while it is enabled; of the visible
  pages, the LED, System Time and Timed Reboot pages (`system`) reload the
  LED daemon and the IGMP page (`igmpproxy`) the IGMP service. No config's
  ucitrack entry reaches the network init.
- The **Wi-Fi apply** is the vendor's: ucitrack's wireless entry runs
  `/usr/sbin/ap-wifi-apply` (set at first boot, since ucitrack is a kept
  setting), which ends in `exec /sbin/wifi`, the vendor restart of every
  SSID (about 100 s without any SSID), as the stock AP3600 does. A save
  during a restart waits for it (the `luci-reload` lock, and `/sbin/wifi`
  holds `/var/lock/wifi.lock`) and then applies the config as committed by
  then; no save is dropped. Before the restart:
  - a config hostapd would refuse (one hostapd serves every SSID of both
    bands, so one bad SSID keeps all of them down) is not applied at all;
    the reason stays in `/var/run/ap-wifi-apply.invalid` until a save
    passes. The view runs the same check (`ap-wifi-apply --check`) before
    it answers, and then says the Wi-Fi settings could not be used and
    stays open;
  - a config the wired-network generator refuses is not applied either
    (the same marker and view message): a VLAN SSID would otherwise come
    up on `br-lan`;
  - `ap-netgen generate` derives the per-SSID networks and their bridges;
    when it changed the network config, `ubus call network reload` creates
    or removes the VLAN bridge (it touches only the changed interfaces, so
    `br-lan` and the lease stay), and an enabled BSS on a bridge other
    than the one of its network leaves it (`remove_device`); the restart
    adds it to the new one.
- A **live wired-network apply** (`ap-net-apply`) serves the Port VLAN and
  the LAN page (address mode, static address, management VLAN): the save
  runs `ap-netgen apply`, which writes the network UCI and starts a
  detached worker that runs `ubus call network reload`, puts any Wi-Fi BSS
  that left its bridge back (`remove_device`/`add_device`), re-adds a
  default route netifd reports but the kernel lacks (right after the
  reload and once more after the link drops), and powers the PHY of every
  moved port down for 3 s so its client renews DHCP. The port carrying the
  gateway (from the `br-lan` forwarding table, captured before the reload
  after one ping to the gateway) never gets that link drop; with a
  management VLAN the lookup uses the bridge that carries the default
  route and maps its `eth3.<VID>` member to `eth3`. The worker waits for a
  running Wi-Fi restart. One worker runs at a time (lock in
  `/var/run/ap-net-apply`; its pid counts only while its command line is
  `ap-net-apply`); a save while it runs is applied after it by the same
  worker. Like the vendor, a saved network change stays applied: nothing
  checks the gateway afterwards or reverts it, at once or at the next
  boot. A save that locks the user out is recovered with the reset button.

## UI rules

- **Visible = working.** A page or control is shown only if its backend
  exists and does something; everything else is hidden from the panel/menu
  and blocked at `luci.forbidden` (403 before the controller), not left as a
  200 page that silently does nothing. `rpc/auth` is the deliberate pre-auth
  API-login exception. The tiles, Setup tabs, dashboard panels and
  Diagnosis steps come from the vendor `luci.gui` through one plaintext
  wrapper (`/usr/lib/lua/luci/gui.lua`, the vendor module kept as
  `gui_vendor.lua`): hidden ids per section, no setup wizard, and the
  image's own pages from `luci/gui_tiles.lua`, which the features extend.
  The vendor templates themselves stay unpatched for this.
- **The UI is the AP LuCI, trimmed.** The AP UI already has the AP
  features (8 SSIDs, the multi-SSID/VLAN model); its cloud, WAN, mesh and
  router pages do not work here and stay hidden. The WR router UI is not
  used.
- **Our text is plain; vendor text is unchanged.** Text this project adds
  carries no internals or overlay wording; the vendor's own strings and the
  vendor apply message are left as they are.
- **LEDs are a userland problem, not a GPIO problem.** The WR board
  exposes all nine LEDs under the WR names; the image replaces the AP's
  one-shot `rc.led` (R92 LEDs, pingcheck) with a live daemon that honours
  the global LED toggle, puts the ports on the kernel `netdev` trigger and
  reads Wi-Fi state from `hostapd_cli status` and the vendor restart in the
  process list — never `wl`, and never netdev carrier as a Wi-Fi signal.
- **Reset and Backup / Restore are the vendor's.** The reset button and
  the Reset page run the vendor reset (see the safety rules); the vendor
  Backup / Restore page creates `sysupgrade -b - | crypt -e` and restores
  with `crypt -d`, `sysupgrade -r`, `preset defaults` and a restart. Both
  pages (and their tiles) exist only while the settings are on flash: on a
  RAM overlay the vendor reset cannot clear them and `preset defaults`
  waits for the flash overlay without end, with the web server already
  stopped. A short press of the reset button (the vendor's WPS start) and
  the WPS button stay no-ops.

## Recovery and the two build variants

The dropbear init, its boot step (`sshctl-ap boot`) and the build's key
live in the **rootfs**, not the overlay. The image has no WR userland, so
the stock WR web UI and its IPSec root path do not exist on it; the rootfs
dropbear and the UBI flasher (`flash-custom.sh`) are the access and update
paths.

- **`image/build.sh --ssh-key <pub>`** (development) puts the key in the
  rootfs (also as `/etc/ssh-build-key`) and ships a dropbear config with
  SSH on. At every boot, before dropbear starts, the boot step copies that
  config from `/rom` over the saved one and adds the key back to
  `/etc/dropbear/authorized_keys`, so no saved setting can take SSH away;
  the page can still switch it off until the next boot. The build id
  (`/etc/ap_build`, image name) ends in `-ssh`.
- **The default build** (public) has no key and ships its dropbear config
  with SSH off. The only shell is through the web UI: the SSH page adds a
  key and turns SSH on (it refuses to turn it on without a key); both are
  kept with the settings. The vendor SSH route stays blocked. Without web
  access there is no shell; after a one-shot flash a power cycle returns
  to the committed slot, and the boot escape or the reset button returns a
  unit with a bad setting to the defaults. The other recovery paths (UART,
  U-Boot TFTP) are in `flashing.md` §4.
