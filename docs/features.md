# Features in the current image

What each exposed LuCI feature does, how it works on the device, and its
limits. Paths are on-device paths. The topology, apply contract and safety
rules behind these are in `design.md`. Hidden/blocked pages are listed at the
end.

## Wi-Fi (multi-SSID)

- **What:** the AP multi-SSID page at `admin/network/wireless/config`. Both
  radios, 8 SSID slots each. First boot brings up the vendor defaults: the
  two main SSIDs `Cudy-XXXX` / `Cudy-XXXX-5G` (`XXXX` = the last four hex
  digits of the factory MAC from `bdinfo mac`), `psk2psk3`, keyed with the
  unit's factory PIN (`bdinfo pin`, the key the stock WR firmware uses),
  both on the main LAN. The extra slots (`Cudy-XXXX-1..3`,
  `Cudy-XXXX-5G-1..3`), the guest slots and MLO start off as the vendor
  ships them; no SSID is on a VLAN.
- **Differences from the AP's first boot:** the AP opens the main and MLO
  SSIDs on first boot; this image keeps the factory key (as the WR
  firmware does). The hidden mesh backhaul VAPs are off, and WPS is
  removed.
- **A disabled main SSID stays off:** the vendor driver brings a radio's
  first BSS (`wl1.1`/`wl0.1`, the main SSID's slot) back on the air when
  the first WPA3 client joins another SSID of that radio, even with the
  main SSID deleted. A vendor join hook (`/etc/wireless/assoc/10-bss-down`)
  then takes every disabled SSID down again (`wl -i <bss> bss down`, as
  the vendor stop does); the mesh and MLO slots stay the vendor's.
- **How:** UCI `wireless` → the vendor `bcm_uci2nv.sh` → nvram → hostapd.
  As on the stock AP3600, every Wi-Fi Save & Apply restarts the whole
  Wi-Fi with the vendor `/sbin/wifi`: every SSID of both bands is gone for
  about 100 s. Save & Apply starts `luci-reload` for the saved configs
  (detached), and ucitrack's wireless entry runs `/usr/sbin/ap-wifi-apply`,
  which checks the config, gives every VLAN SSID its bridge (see Per-SSID
  VLAN) and then runs `/sbin/wifi`. A save during a restart waits for it
  (`luci-reload` lock, `/var/lock/wifi.lock`) and then applies the config
  as it is by then; no save is dropped. The SSID dialog, the enable switch
  and remove button of each SSID and each band's Advanced Settings all end
  in the same apply dialog. After a remove or enable switch the dialog
  closes and only the SSID tables are refreshed (the vendor's behaviour);
  after other saves it reloads the page.
- **Channel and width while a band restarts:** the vendor band page builds
  its channel list (and on 5 GHz its width list) from the running radio;
  while the band's SSID is not up (the restart, the 5 GHz DFS wait, a
  Wi-Fi Schedule off time, no SSID enabled) those lists hold only Auto, and
  the page's Save & Apply, Add and remove buttons all submit them. A
  plaintext model around the vendor page
  (`multi_ssid_config_vendor.lua`) adds the radio's saved channel and width
  to such a list, so the page shows the saved values and a submit keeps
  them; the full lists return once the band is up.
- **Config check before the restart:** one hostapd serves every SSID of
  both bands and refuses the whole config on one bad SSID. `ap-wifi-apply`
  first checks every ordinary SSID slot, disabled and deleted ones too
  (not the mesh or MLO slots): an SSID of 1–32 bytes, an encryption from
  the vendor set (`none`, `psk`, `psk2`, `psk-mixed`, `psk3`, `psk2psk3`),
  and for the PSK modes a key of 8–63 printable characters or 64 hex
  digits. A config that fails never reaches `/sbin/wifi`: the running
  Wi-Fi stays, the reason goes to syslog and
  `/var/run/ap-wifi-apply.invalid` holds it until a save passes. The Save &
  Apply dialog runs the same check (`ap-wifi-apply --check`) and then says
  "These Wi-Fi settings could not be used. Check the SSID and password and
  save again." The settings stay committed, so the next save is checked
  against them again.
- **Removed/hidden controls:** the SSID dialog is the vendor's with a
  plaintext model around it that leaves out the per-band and per-client
  **rate-limit** fields (no tc/nft backend exists), the **enterprise/OWE**
  modes with their RADIUS fields, and generic **SSID isolation** (it needs
  the vendor cvlan policy); a stored value of those options stays as it
  is. The encryption list is `none`, `psk-mixed`, `psk2`, `psk2psk3` and
  `psk3`. The **MLO** tab is hidden with the vendor's own flag
  (`wireless.mld0.ui_hidden=1`, set at first boot) and its pages are
  blocked: only one MLD slot is wired and it is untested. The single-SSID
  and router layouts of the Wi-Fi page (`config/simple`, `general`,
  `multissid`, `combine`, `uncombine`, `combo`) are blocked.
- **Limits:** the mesh VAPs `wl0.3`/`wl1.3` stay down and are never
  touched.

## Per-SSID VLAN

- **What:** the numeric VLAN field on each SSID. Empty/0 keeps the SSID on
  the main LAN; 10–4094 puts it on its own VLAN.
- **How:** the wired-network generator `/usr/sbin/ap-netgen` (see Port
  VLAN) reads `wireless.<vap>.vlan` and, for 10–4094, sets the VAP's
  `network` to `vlan<VID>` and gives the VLAN its `network.vlan<VID>` Linux
  bridge over `eth3.<VID>`. It runs at boot (before netifd) and from the
  Wi-Fi apply; clearing the field moves the VAP back to `lan`, and the
  bridge goes once no port or management VLAN uses it either (see
  `design.md`). The vendor cvlan/`vlan` service stays off.
- **Live apply:** a per-SSID VLAN change applies with the Wi-Fi save.
  Before `/sbin/wifi`, `ap-wifi-apply` runs `ap-netgen generate` and, when
  the network config changed, `ubus call network reload`, which only
  touches the changed interfaces (`br-lan` and the lease stay). An enabled
  BSS left on the bridge of its old network is removed from it through
  netifd. A save the generator refuses (an invalid port, address or VLAN
  setting, set outside the pages) is not applied.
- **Limits:** a VLAN SSID has no DHCP/L3 on the AP (static clients) unless
  the upstream router serves that VLAN. Shares the `network.vlan<VID>`
  bridges with Port VLAN.

## Wi-Fi Schedule

- **What:** the vendor Wi-Fi Schedule page, per schedule entry (days, stop
  and start time, "force" to switch off even with clients connected),
  switching all Wi-Fi off and on.
- **How:** the vendor backend `/usr/bin/wifi_schedule.sh`, unchanged. A
  page save runs `wifi_schedule.sh cron`, which writes one cron job per
  stop and start time (`/etc/crontabs/root`). The stop job runs
  `/sbin/wifi down` (every SSID of both bands; without "force" it waits
  while a client is connected and retries every 10 minutes), the start job
  runs `/sbin/wifi` when no SSID is up. The driver modules stay loaded:
  `unload_modules` is 0 (set at first boot; the page has no such option).
  The crontab is not kept across builds and the script does nothing before
  the clock is set, so an ntp hotplug after `99-setclock`
  (`/etc/hotplug.d/ntp/99-wifi-schedule`) runs `wifi_schedule.sh cron`
  once per boot when the clock is first set. The script's notice to the
  cloud agent fails without effect (cmagent is off).
- **Limits:** needs a synced clock (see Time sync). Switching on is a full
  Wi-Fi restart (about 100 s). The schedule acts only at its stop and start
  times: a reboot, or a Wi-Fi save, inside an off window brings the Wi-Fi
  up until the next stop time. While the Wi-Fi is off, the Wi-Fi LEDs blink
  fast for up to 90 s and are then off.

## LAN settings

- **What:** a plain DHCP/Static LAN page (`admin/network/lan`).
- **How:** `/etc/config/lansettings` backs the page; the wired-network
  generator `/usr/sbin/ap-netgen` (see Port VLAN) writes the network
  config from it. When the **management VLAN** is on it carries the AP's
  **only** address: `network.lan` becomes `proto none` / `ipv6 0`, the
  DHCP alias is disabled, and a `network.mgmt` interface (`@vlan<VID>`,
  DHCP) is the management path; turning it off restores the main LAN
  address. With an invalid LAN-port config the save is refused. The web
  server listens on all addresses; no DHCP server is configured.
- **Live apply:** a page save runs `ap-netgen apply`, which writes the
  config and hands it to `/usr/sbin/ap-net-apply` (see Port VLAN): the
  address mode, a static address or the management VLAN change on the
  running unit. Like stock, a saved change stays applied; a save that cuts
  off management is recovered with the reset button (see Settings). The
  AP's address can change with the save; the page text points to the
  router's DHCP client list. A static address keeps its gateway route
  across the switch.
- **Fallback address:** in DHCP mode, when no lease has arrived for about a
  minute, the AP also answers on `192.168.10.254` (on the management VLAN
  when that is on) and drops it as soon as a lease arrives; it comes back if
  the lease is lost. Static mode defaults to `192.168.10.254`, the vendor
  address. Several new units on a network without DHCP would collide on
  `.254`, so set them up one at a time.

## Port VLAN

- **What:** the LAN-ports editor at `admin/network/lanports`: rows for
  LAN1-3 and WAN, each with a PVID and tagged VLANs; the mode (access/trunk)
  is derived.
- **How:** `/etc/config/lanports` is the source of the port roles.
  `/usr/sbin/ap-netgen` is the one writer of the wired network config: from
  `lanports`, `lansettings` (LAN settings) and the SSIDs' VLANs it writes
  `network.lan.ifname`, every `network.vlan<VID>` bridge, the address
  interfaces and each SSID's network in one pass, after checking all of
  them (one invalid value changes nothing). The S17 boot service runs
  `ap-netgen generate` before netifd. A save runs `ap-netgen apply`: it
  writes the config and hands it to `/usr/sbin/ap-net-apply`, which applies
  it to the running network (netifd reload, Wi-Fi BSS bridge repair, a 3 s
  PHY power-off on each moved port so its client renews DHCP, never on the
  port carrying the gateway). `ap-netgen check` only checks. A port with
  tagged VLANs is a trunk. All VLANs are software bridges; no hardware VLAN
  setters. A VLAN no port, SSID or management VLAN uses loses its bridge
  with the same save.
- **Limits:** LAN1 is not locked. Like stock, a saved change stays
  applied, also when it cuts off management; the reset button is the
  recovery (see Settings). A save made while an apply runs is applied after
  it. A WAN PVID other than 1 carries the main network as tagged VLAN 1
  (`eth3.1`); not yet tested on the unit.

## Devices

- **What:** the vendor `admin/network/devices` page and the dashboard
  Devices tile, fed by a local device list (no cloud).
- **How:** Wi-Fi clients from the vendor `wireless stalist`, each with the
  SSID of its BSS shown next to the band ("5G WiFi (name)"); wired clients
  from the bridge FDB on LAN1-3 (excluding WAN and the port carrying the
  gateway MAC). A "Link Rate" column stands in for the vendor real-time
  rate. `cmagent` stays off; a shim stands in for the vendor
  cloud/`mcore.devlist()` path. Restriction/rate/cloud sub-routes are
  blocked. The dashboard tile counts Wi-Fi stations only; the Devices page
  Status tab and list include wired clients.
- **Addresses:** the AP's own ARP table holds only the hosts it talks to,
  so `/usr/sbin/ap-devlearn` (procd, S99) learns client addresses
  passively from one capture per port of each `br-*` bridge, filtered in
  the kernel to ARP and DHCP: sender MAC/IP, DHCP ACK chaddr → yiaddr. No
  promiscuous mode, netfilter or bridge hook. The captures run as the
  tcpdump copy `ap-devlearn-dump`, so the vendor Packet Capture page does
  not stop them. `/tmp/ap-devlearn.table` holds one line per client,
  `MAC IP BRIDGE SEEN [NAME]`, at most 512 entries; an entry unseen for a
  day is dropped. The list takes the kernel ARP entry first, then the
  learned one. A quiet client shows its address after its next ARP or DHCP
  renewal.
- **Names:** the learner also takes the client's own name from its DHCP
  requests: option 12 (Host Name), else the first label of option 81
  (Client FQDN). Names in server replies are ignored. The name is cut to
  63 characters, and every run of characters outside letters, digits, `.`,
  `_` and `-` becomes one `-`; a name without a letter or digit is
  dropped. The Devices page escapes the name. Name order: the name set on
  the device details page (UCI `luci` devname), then the learned name, then
  the vendor sources (mcore hostname table, a lease file, the station's
  hostname from `wireless stalist`). An empty name field on the details
  page shows the list's name as its placeholder. A client shows its name
  after its next DHCP request (at the latest the renewal at half the lease
  time).
- **Cost:** nothing at idle; hardware-forwarded flows bypass the capture.
  Every frame the Linux stack sends is cloned once for the capture, so
  very fast local, non-accelerated traffic is not yet measured.
- **Limits:** a client that sends no DHCP name (or uses a static address)
  stays "Unknown" until it gets a device name (no reverse DNS, mDNS or
  NetBIOS source). Non-ASCII names lose their non-ASCII characters
  ("Müller-PC" becomes `M-ller-PC`).

## Dashboard Status panel

- **What:** the first row of the Status panel.
- **How:** labelled "Network", based only on the IPv4 default gateway
  answering a cached ping (or showing an address when no gateway is set),
  with a " (VLAN <VID>)" suffix when a management VLAN runs.

## SSH

- **What:** an SSH page: a dropbear on/off toggle, a WOL-style authorized-key
  list (add/delete), and a last-key guard.
- **Defaults:** the default build has no key and SSH is off; adding a key
  on the page and switching SSH on is the only way to a shell. An
  `image/build.sh --ssh-key <pub>` build has that key and starts SSH at
  every boot.
- **How:** the vendor `/etc/init.d/dropbear` (S19, under procd) runs
  dropbear from `/etc/config/dropbear`. Its debug-board gate is removed,
  and dropbear always runs with password logins off (`-s`); the config's
  password options are kept at 0 too. The page's switch is the config's
  `enable` flag: `/usr/sbin/sshctl-ap` sets it, reloads the init and waits
  until port 22 listens (or stops listening). It also writes the key list
  to `/etc/dropbear/authorized_keys`, the only key file OpenWrt's dropbear
  reads for root; deleting the last key while SSH is on is refused. The
  status ("Running on port 22") is the port 22 listener, so a session that
  outlives a stop does not count.
- **Boot step:** the init runs `sshctl-ap boot` before the start. On an
  `--ssh-key` build it puts the build's dropbear config (on, port 22) and
  its key back from the read-only root at every boot.
- **Limits:** the init creates the host keys (ed25519, ECDSA, RSA; about
  4 s on the first start) and they are kept with the settings; a boot on
  the RAM overlay (boot escape) or after a reset brings new ones. The keys
  live only in `/etc/dropbear`, which a reset clears. On an `--ssh-key`
  build the SSH switch and the key list cannot take away SSH at boot.
  Moving from an `--ssh-key` build to a public one keeps the kept SSH
  settings: SSH stays on with the build's key in the list until the page
  switches it off and deletes the key.

## First access (admin password)

- **What:** no admin password ships. The first visit to the web UI shows the
  vendor "Create an administrator password" form; the password set there is
  the login from then on. As on the vendor firmware, the first login also
  sets the time zone from the browser (until then it is `CET-1` on DE
  units, `PST8` otherwise).
- **Limits:** the password is kept with the settings, also across a
  firmware update; the form returns only after a reset (or on a boot on the
  RAM overlay).

## Time sync (NTP)

- **What:** the clock is synced so time-dependent features (Wi-Fi Schedule,
  the Status check) work.
- **How:** the vendor `sysntpd` and the vendor **System Time** page,
  unchanged. "Get from Internet" (the default) runs ntpd with the editable
  NTP server list (default: the four `openwrt.pool.ntp.org` names) and
  DHCP option-42 servers, plus a second ntpd with the vendor's fixed public
  servers (`time.windows.com`, `time.nist.gov`, ...). "Get from Managing
  Device" sets the clock once from the browser's clock on Save and stops
  ntpd; "Manual" sets the entered time and stops ntpd. The `99-setclock`
  hook, which marks the clock as set (`/tmp/.timeclock`), is guarded so a
  sync never starts the disabled firewall.
- **Limits:** "Get from Internet" needs internet access through the gateway.
  The unit has no RTC: with "Get from Managing Device" or "Manual" a reboot
  starts the clock from the newest file time in `/etc` (sysfixtime), so the
  time is off until the next Save.

## LED Control

- **What:** the `admin/system/leds` global LED on/off toggle, and LEDs that
  follow the live state of the unit.
- **States:**

  | LED | On | Slow blink (1 s / 1 s) | Fast blink (150 / 150 ms) | Off |
  |---|---|---|---|---|
  | LAN1-3, WAN | link | - | - | no link |
  | Wi-Fi 2.4 / 5 GHz | an enabled SSID of the band is up (hostapd `ENABLED`) | DFS channel check (5 GHz after boot, 60 s+) | Wi-Fi restarting: the vendor restart (`/sbin/wifi`) runs, or hostapd is not up yet within 90 s after it or 180 s after boot | band disabled, all its SSIDs disabled, or hostapd not up after that grace (failed start, or switched off by the Wi-Fi Schedule) |
  | Internet green | the default gateway answers | - | - | otherwise |
  | Internet red | no default route, or the gateway does not answer | only the fallback address `192.168.10.254` is up (no lease) | - | the gateway answers |
  | Status | booted | - | a live network change runs (Port VLAN / LAN page apply) | - |

  With the LED switch off every LED is off and has no trigger; switching it
  on restores all of them without a reboot.
- **How:** `/usr/sbin/ap-leds`, a procd daemon (respawned) behind the vendor
  `led` service name. The ports use the kernel `netdev` trigger (link only,
  no activity blink: LAN1=eth2, LAN2=eth1, LAN3=eth0, WAN=eth3). Every
  second the daemon checks the Wi-Fi UCI (enabled AP SSIDs on enabled
  bands; never the mesh or MLO slots) and asks `hostapd_cli status` every
  5 s while a band is steady, every second while its LED blinks; the
  vendor restart process is looked up in the process list. Interface
  carrier/operstate is not used for Wi-Fi: the BSS netdevs come back up
  while hostapd is still down. Every 10 s (and at once when the default
  route changes) it checks the gateway: a dashboard gateway result newer
  than its last check is reused, otherwise one ping. The fallback address
  state comes from netifd. The status LED follows the `ap-net-apply` lock.
  LED sysfs is written only on a state change, and an LED changed by
  something else is put back within 10 s. The LED page save runs
  `/etc/init.d/led reload`, which signals the daemon to re-read
  `system.@system[0].leds`. No `wl` call, no Wi-Fi or network restart.

## Timed Reboot

- **What:** the vendor `admin/system/autoreboot` page: a daily or weekly
  restart at a set time.
- **How:** the page saves `system.reboot` and runs the vendor
  `/etc/init.d/autoreboot`, which writes the matching line to the root
  crontab (or removes it) and restarts cron. The same init runs at every
  boot (S99), so the job follows the saved setting after a reboot and a
  firmware update. The restart waits for a synced clock
  (`/tmp/.timeclock`).
- **Limits:** not yet driven end-to-end on the unit.

## Settings, firmware updates and reset

The overlay mechanism (the preinit, the keep list, the boot escape, the
reset gesture and the RAM-overlay fallback) is in `design.md`; this is the
behaviour a user sees.

- **Saved settings last.** The settings are on the vendor overlay
  (`rootfs_data`, shared by both A/B slots). Every UCI config, the admin and
  root passwords, the SSH keys and switch, and uploads survive a reboot and
  a power cycle.
- **Firmware update** (flash to the other slot with `--keep-config`): the
  first boot of a new build keeps only the settings (the `AP_OV_KEEP` keep
  list: the UCI configs, the user/password files, the SSH keys and switch,
  the uploads and the web certificate) and drops every other file of the
  previous image, so nothing of it shadows the new one. The first-boot
  defaults then run again over the kept settings. The same build keeps
  everything; an overlay written by the stock firmware (or anything that
  is not this image) is cleared on the first boot. The crontab is not a
  setting: a new build starts without one, Timed Reboot adds its job from
  the saved setting at every boot, and the Wi-Fi Schedule its jobs once
  the clock is set.
- **Boot escape:** roughly 5 s after power-on the red internet LED blinks
  fast for 3 s. A press of the reset button in that window boots this time
  on a RAM overlay: the saved settings are neither used nor changed, and the
  unit comes up with the first-boot defaults (a bad setting can be fixed
  from the UI after a normal boot, or cleared with the reset button). The
  LED stays on for a second when the press was seen. Never hold the button
  from power-on: U-Boot takes a 3 s hold as its own TFTP recovery.
- **Reset button** (the vendor gesture): on the running unit, hold it 2 s
  or longer — every LED then blinks fast — and release. The unit runs the
  vendor reset (`preset restore`, here the vendor `firstboot`: the saved
  settings and the Wi-Fi NVRAM working copies in `/data` are deleted) and
  restarts with the first-boot defaults (factory SSIDs and key, DHCP with
  the fallback address, a new admin password on the first visit, the
  build's SSH state, a new host key). Held 60 s or longer, every LED blinks
  slowly and the release runs the vendor's `jffs2reset -y` instead (the
  settings only; the NVRAM copies stay). A shorter press does nothing (the
  WPS button handler is a logging no-op). Presses before the boot finished
  do not count. On a boot on the RAM overlay every hold of 2 s or longer
  runs `ap-reset`, which empties `rootfs_data`, removes the same NVRAM
  copies and restarts. The vendor NVRAM code rebuilds the copies at boot;
  calibration, licenses, the factory data and the boot state are never
  touched. The LEDs blink through the LED daemon (also with the LED switch
  off), within a second of the 2 s and 60 s marks; a reset that fails ends
  the blink. As on stock, the reset is also the recovery from a LAN page
  or Port VLAN save that cuts off management: nothing reverts a saved
  network change. (The button handler is in `design.md`.)
- **Reset page** (System, Reset): the vendor page; it shows the default
  address, SSIDs and key, and its button runs the same vendor reset as the
  2 s hold.
- **Backup / Restore page** (System): the vendor page. "Generate backup"
  downloads `backup-<hostname>-<date>.bin`, the vendor `sysupgrade -b`
  archive encrypted with the vendor `crypt` (the `/etc/config` files, the
  passwords, the SSH keys, the web certificate and the vendor's other kept
  files). Restore uploads such a file; the page decrypts and checks it,
  and on confirmation unpacks it (`sysupgrade -r`), re-runs the first-boot
  defaults over it (`preset defaults`) and restarts. The archive also holds
  image files (`rc.local`, `inittab`, ...): after a restore the next boot
  keeps only the settings, as after a firmware update, so those never
  shadow the image. A backup of another build or of the stock firmware is
  not refused; its files replace the current ones. Both pages and their
  tiles appear only while the settings are on flash (not on a boot on the
  RAM overlay).
- **If the overlay cannot be used**, the unit boots on a RAM overlay with
  the first-boot defaults (the reason is in the kernel log and
  `/tmp/ap-overlay.state`); the reset button then empties the volume and the
  next boot starts a fresh overlay.

## IGMP snooping

- **What:** the vendor IGMP page (`admin/network/igmp`); on an AP it has
  only the "IGMP Snooping" switch (on by default).
- **How:** the vendor `igmpproxy` service (S98) writes `/var/mcpd.conf`
  from `/etc/config/igmpproxy` and the network config and runs Broadcom
  `mcpd` under procd. `br-lan` (the only bridge with `mode lan`) gets
  blocking snooping: multicast goes only to ports and stations that joined
  the group, except the vendor exceptions (SSDP `239.255.255.250`,
  `224.0.255.135`) and link-local groups. The VLAN bridges get the
  vendor's standard mode (flooded) and are not snooped. There is no
  upstream (no `network.wan`), so nothing is proxied; the service's
  firewall rules go nowhere because the firewall is off. Nothing in it
  touches the bridge netfilter hook (the build checks this).
- **Limits:** a change on the page applies at the next restart (the apply
  contract restarts no service). A VLAN bridge added later keeps the
  kernel default until the next restart. The service waits 3 s at start
  and rewrites `/etc/config/igmpproxy` at every start. Not yet tested on
  the unit.

## Hidden, blocked and removed

- **WPS — removed:** the first-boot defaults set
  `wireless.wlan00.wps_disabled=1`, the vendor `bcm_uci2nv.sh` turns it into
  nvram `wps_disabled=1`, and the vendor hostapd config generator
  (`libnv2hapdcfg.so`) then writes `wps_state=0` for every BSS, also for
  BSSes with nvram `wps_mode=enabled` (the build checks that the vendor
  files still carry this chain). The WPS button handlers are logging
  no-ops and the WPS page/tile are blocked/hidden.
- **Captive portal — disabled:** the `l2portal` bridge hook needs
  `bridge-nf-call-custom=1`, which breaks the wired path, so the service
  stays off and the portal config page and Setup tab are blocked/hidden.
- **Rate limiting — not implemented:** the vendor nft-qos path needs the
  same unsafe bridge hook; the controls are removed and both QoS routes
  (`admin/services/qos`, `qos/limit`) are blocked.
- **Route blocking:** `luci.forbidden` returns 403 (before the controller)
  for the firmware update, preset (Generate preset settings, Allow reset to
  factory default), SSH-page, autoupgrade and servicectl routes and the
  rich RPC routes (`rpc/conf_backup`, `rpc/conf_restore` and the other app
  calls; the Backup / Restore page uses none of them), for the setup
  wizard, the operation mode, the repeater (WDS) join, the router guest
  network, the MLO pages, parental control, and the
  cloud/WAN/VPN/mesh/DHCP/firewall/switch/VLAN/routing and other unbacked
  vendor pages; Backup / Restore and Reset on a RAM overlay boot.
  `rpc/auth` stays reachable (pre-auth API login). `/sbin/sysupgrade`
  refuses to flash (the vendor script, kept as
  `/usr/libexec/sysupgrade.vendor`, gets only `-b <file>` and
  `-r <file>`), and `/sbin/autoupgrade` refuses to run.
- **Administration:** the Local Managers choice (All / Specified Devices)
  is hidden: only the vendor firewall enforces it, and the firewall is off.
  HTTPS Only stays.
- **Diagnosis:** the wireless step checks the Wi-Fi config and status
  (disabled or unencrypted SSIDs, 5 GHz width); the vendor radio scan in
  its log collection is removed.
- **Unaudited visible pages:** WOL, Administration / Admin Account /
  Language / System Time, and the Tools (ping/traceroute/nslookup/
  tcpdump/syslog) render and return 200 but have not been driven
  end-to-end; treat them as present-but-unverified.
