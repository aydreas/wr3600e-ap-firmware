# Cudy WR3600E as a Wi-Fi 7 access point

This project runs Cudy's own AP3600 access point software on the Cudy
WR3600E V1.0. The unit becomes a multi-SSID access point with up to eight
networks per band, VLANs on every SSID and port, and a management VLAN. It
is managed from a local web page with no cloud agent, and a guided revert
takes it back to the stock firmware.

> **Hardware:** Cudy WR3600E **V1.0 (R82) only**. Check the label on the
> unit. This image is not for other revisions or other Cudy models.
>
> **Install:** the included installer only works on a WR3600E running
> stock firmware **2.3.15 or older**. Newer stock firmware (2.5.42 and
> later) closes the root access it needs.
>
> **It is an access point, not a router.** Your existing router keeps doing
> routing, DHCP and the firewall.
>
> **A community project.** Not made, supported or endorsed by Cudy.

## New features

- **Up to 8 SSIDs per band** (2.4 and 5 GHz), for home, guests, IoT, work
  and so on.
- **VLANs.** Each SSID can have its own VLAN. Each Ethernet port is an
  access or trunk port, with a native VLAN and tagged VLANs.
- **Management VLAN.** The AP can be limited to a separate admin network.
- **Any port as the uplink.** Any of the four Ethernet ports can connect to
  your router.
- **Address changes without a reboot.** A new address mode, static
  address or management VLAN applies on the running AP. The stock LAN
  page sends you to the reboot page after every save.
- **Fallback address.** Without a DHCP server the AP is still reachable at
  `192.168.10.254`.
- **No cloud.** Cudy's cloud agent is off; the AP is managed only from its
  local web page.
- **SSH with full root access.** The stock firmware has no SSH. It is off
  by default; when turned on from the web page it accepts keys only, never
  passwords.
- **More in the client list.** It shows the SSID and link rate of each
  Wi-Fi client. The AP fills in IP addresses and names from the clients'
  own ARP and DHCP traffic, without the router's help.
- **One-time clean boot.** A button press at power-on starts the AP once
  without your saved settings.
- **Non-destructive install.** The installer writes the spare firmware
  slot and leaves the stock firmware, bootloader and factory data alone.
  The unit keeps its MAC address, Wi-Fi key and radio calibration.

## Fixes for vendor bugs

- **A bad Wi-Fi setting no longer takes every network down.** Cudy's Wi-Fi
  service refuses the whole configuration when one SSID has an invalid
  name or password, which leaves all SSIDs off. The settings are now
  checked before the Wi-Fi restarts, so the running networks stay up.
- **A disabled main SSID stays off.** Cudy's Wi-Fi driver turns a band's
  main SSID back on when the first WPA3 client joins another SSID on that
  band. The AP now switches it off again.
- **Channel and width keep their saved values.** During a Wi-Fi restart or
  the 5 GHz radar check, Cudy's band page offers only "Auto", so saving the
  page then reset both. The page now keeps the saved channel and width.

## Good to know

- **Access point only.** No WAN, NAT, firewall, DHCP server, VPN, QoS,
  parental controls or captive portal. Your router handles those.
- **A VLAN SSID needs your router to serve that VLAN**, for example to
  hand out addresses on it.
- **Not enabled:** WPS, MLO (Wi-Fi 7 multi-link), per-client speed
  limits, enterprise Wi-Fi (RADIUS), OWE and client isolation.
- **No web firmware update.** Later updates are a manual SSH step for now
  (see [`docs/flashing.md`](docs/flashing.md)).
- **You need a Linux computer** for the install.

## Install

### You need

- A **Cudy WR3600E V1.0** on stock firmware **2.3.15 or older**. Only the
  tested version and earlier builds work; **newer stock firmware (2.5.42
  and later) does not**, because it closes the root access the installer
  needs. On those units the install stops before anything is written.
- The **stock web UI admin password**.
- A **Linux computer** connected by cable to a LAN port of the WR.
- An **upstream router** for after the install.

### Run the installer

```sh
git clone https://github.com/aydreas/wr3600e-ap-firmware.git
cd wr3600e-ap-firmware
sudo ./env-setup.sh     # once, installs the build tools
./install.sh
```

The installer checks that the unit is a WR3600E V1.0. Then it:

1. downloads Cudy's firmware (once),
2. builds the image on your computer, with SSH off,
3. logs into the stock web UI and gets temporary root access,
4. checks the free space, writes the spare firmware slot and reboots into
   it,
5. waits for the new web UI and checks the build.

Your old router settings are not carried over: the AP starts fresh. **Do not
unplug the power during the install.**

For temporary root access the installer creates a key at
`build/install-key`. Use `--key` to supply your own instead. The key is not
put into the new image.

Useful options:

```sh
./install.sh --host 192.168.10.1                # skip the address prompt
./install.sh --dry-run                          # everything except the write
./install.sh --image artifacts/ap-r82-<id>.bin  # use a prebuilt image
./install.sh --key ~/.ssh/id_ed25519            # use your own key
./install.sh --force                            # skip the hardware check
```

### First boot

1. Connect any port of the AP to your router. The AP gets its address by
   DHCP: look for it in your router's client list. Without DHCP, use
   `192.168.10.254` (give your computer an address in `192.168.10.x`).
   Without DHCP, set up several units one at a time.
2. Open the web page and create your admin password.
3. The factory Wi-Fi names and key are on the unit's label.

**SSH is off.** You need it to update or go back to stock. To turn it on,
open `System → SSH`, add a public key (for example `build/install-key.pub`)
and switch SSH on.

## Back to stock

1. Turn on SSH on the AP (`System → SSH`).
2. Run, with the matching private key:
   ```sh
   ./install.sh --revert --host <ap-ip> --key build/install-key
   ```
3. Type `REVERT` to confirm. The stock firmware (Cudy's WR3600E 2.3.15) is
   written back, the settings are reset and the unit reboots.
4. The stock router comes back at `192.168.10.1` and asks for a new admin
   password.

## If something goes wrong

- **A setting locked you out:** hold the reset button for 2 seconds to
  restore the AP defaults.
- **You want to boot once without your settings:** press the reset button
  while the red internet LED blinks fast, a few seconds after power-on.
- **A new image does not boot:** the previous firmware is still on the
  other slot. See [`docs/flashing.md`](docs/flashing.md) for recovery.
- **Never unplug the power during a flash.**

## For developers

```sh
tools/fetch-firmware.sh                    # Cudy firmware into vendor/
image/build.sh                             # public image (SSH off)
image/build.sh --ssh-key dev-ssh-key.pub   # development image (SSH on)
# no dev-ssh-key yet: ssh-keygen -t ed25519 -N '' -f dev-ssh-key
tests/host.sh                              # checks on this computer
tests/run.sh                               # checks on a running unit
```

More detail is in [`docs/`](docs/): [hardware](docs/hardware.md),
[design](docs/design.md), [features](docs/features.md),
[flashing](docs/flashing.md) and [roadmap](docs/roadmap.md).

## License

The project's own code is **GPL-2.0-only** (`LICENSE`); `NOTICE` lists the
few derived files. Cudy's firmware is downloaded on your computer and is not
redistributed here. This is a community project, not affiliated with or
endorsed by Cudy.
