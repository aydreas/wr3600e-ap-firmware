# Flashing the Cudy BCM6764 boards

The practical companion to `hardware.md`: why the stock upgrade paths reject
a modified image, how to get a root shell on a stock WR to install the first
one, and the A/B flash, commit and recovery procedure for the images this
project builds.

The stock WR web UI and its IPSec root handler (§2) apply only while a stock
WR slot is running. On an AP slot, SSH is the rootfs dropbear and updates go
through the UBI flasher (§3).

## 1. Why the stock upgrade paths reject a modified image

One RSA-2048 public key is embedded in both U-Boot builds and both
`oem-check` binaries. `sysupgrade` and the web upgrade
(`platform_check_image` → `oem-check`) and U-Boot TFTP recovery all check
the FIT board name (the FIT `description`, `R82`/`R92`) and the RSA
signature over the whole FIT; boot itself checks only the SHA-256 hashes,
not authenticity. Any change to the kernel, DTB or SquashFS fails
(`RSAVerify(): Hash check failed!`); a genuine AP3600 image (`description`
`R92`) is refused on a WR3600E, and changing the description invalidates the
signature. The Cudy trailer is not a bypass (`platform_check_image` calls
`oem-check` after `fwtool_check_image` reads the trailer), and
`sysupgrade -F` is no help: the check returns before any section is
extracted, so the forced upgrade has nothing to write.

Only Cudy holds the private key, so a modified image reaches either device
only through a root shell (write the UBI volumes directly), UART to U-Boot,
or a NAND programmer. Secure boot in the Broadcom BootROM (OTP-fused) cannot
be determined from the images.

## 2. Root shell on a stock WR3600E (to install the first image)

The root primitive on stock WR 2.3.15 is the IPSec connection handler at
`admin/network/vpn/ipsecs2s/conn/<arg>`, which builds `ipsec status <arg>`
with the argument **unquoted** and runs it as uid 0. A literal `/` in the
injected command is split off by the dispatcher, so paths are built at run
time from `p=$(printf '\057')`.

`tools/enable-root.py` drives it with the web UI login (the real
administrator password, read from stdin) or the browser's `sysauth`
cookie:

```sh
printf '%s\n' "$password" |
    tools/enable-root.py --host <ap-ip> --password-stdin --check-ipsec
printf '%s\n' "$password" |
    tools/enable-root.py --host <ap-ip> --password-stdin --ipsec-install

tools/enable-root.py --host <ap-ip> --cookie '<sysauth>' --check-ipsec
tools/enable-root.py --host <ap-ip> --cookie '<sysauth>' --ipsec-install
```

The password login fetches the vendor login form and computes
`sha256(sha256(password + salt) + token)`, exactly as the vendor page's
JavaScript does; the cookie path skips the login. `--check-ipsec` runs only
`test`/`id`/`echo` and proves uid 0 without writing anything.
`--ipsec-install` writes `/etc/dropbear/authorized_keys`, generates an
ed25519 host key, starts dropbear directly with password logins off (`-s`;
the stock init refuses while `/etc/rom_release` exists), and verifies
`ssh … id` returns uid 0. The key defaults to `./dev-ssh-key`.

**This handler is WR-only, and only on stock 2.3.15 or older.** Stock WR
2.5.42 and later close it, so the first install then needs that older stock
or UART. The AP 2.5.11 `ipsec` controller single-quotes the argument. On an
AP slot, use the AP SSH page or a key baked into the rootfs; see §4 and
`design.md` ("Recovery and the two build variants").

## 3. Building and flashing

`image/build.sh` unpacks the pinned vendor AP rootfs, applies the features
under `image/features/`, rebuilds the SquashFS and produces a FIT with two
sections: `bootfs` (the WR bootfs with the WR R82 device tree, carrying the
AP kernel) and `nand_squashfs`. The build is in the `README.md`; the image
design and the WR/AP module and board-DB deltas are in `design.md` and
`hardware.md`. No Cudy trailer is added: the image is written to the UBI
volumes directly, not through the stock web upgrade.

For a stock unit, `./install.sh` does the whole first install (`README.md`).
It flashes with `--keep-config` and commits directly, because the public
image has no SSH; the one-shot flow below needs SSH on the unit (a running
AP, or a first-install `--ssh-key` image) to verify before committing.

With SSH to the unit, flash the AP image to the **inactive** slot one-shot
so the running slot stays the fallback, then commit after it verifies:

```sh
scp -O -i dev-ssh-key artifacts/<image>.bin tools/flash-custom.sh root@<ap-ip>:/tmp/
ssh -i dev-ssh-key root@<ap-ip> \
    'sh /tmp/flash-custom.sh --dry-run --once --keep-config --slot <inactive> /tmp/<image>.bin'
ssh -i dev-ssh-key root@<ap-ip> \
    'sh /tmp/flash-custom.sh --yes --once --keep-config --slot <inactive> /tmp/<image>.bin'
# after it verifies:
ssh -i dev-ssh-key root@<ap-ip> 'bcm_bootstate +<slot>; bcm_bootstate <5|7>'
```

`bcm_bootstate +<slot>` commits; `bcm_bootstate 5|7` sets slot 1 (5) or slot
2 (7) as the boot partition. This is also the update path for a running AP:
enable SSH on the AP web page, substitute your own key for `dev-ssh-key`,
and flash a new build to the inactive slot with `--keep-config`.

`flash-custom.sh`:

1. Parses the FIT with the device's `dumpimage` and extracts `bootfs` and
   `nand_squashfs`.
2. Detects the active rootfs from `get_rootfs_dev.sh` (`rootfs1` → slot 2,
   `rootfs2` → slot 1); `--slot N` overrides it. The volume IDs are fixed by
   `linux_nonubifs.ubinize` (slot 1: bootfs vol 3, rootfs vol 4; slot 2:
   vol 5, vol 6), and U-Boot builds the kernel command line as
   `root=/dev/ubiblock0_<id>`.
3. Before writing, reads the UBI geometry and the inactive volumes'
   reserved eraseblocks and refuses the flash if the new sections do not
   fit (the AP rootfs is 640 KiB larger than the stock WR rootfs, so this is
   not a formality). `--dry-run` prints the calculation.
4. Removes and recreates the inactive `bootfsN`/`rootfsN` volumes (IDs
   preserved) and writes them with `ubiupdatevol`.
5. With `--once`, commits the running (safe) slot and arms a single boot of
   the new slot (`bcm_bootstate 6`/`8`), so a power cycle returns to the
   safe slot; without it, commits the new slot and selects it for the next
   boot (`bcm_bootstate 5`/`7`).
6. Unless `--keep-config`, resets the settings overlay: `jffs2reset -y` when
   `rootfs_data` is mounted, else `ubiupdatevol -t` on the `rootfs_data`
   volume (a RAM-overlay boot, where `jffs2reset` cannot erase an unmounted
   volume). It touches only `rootfs_data`, never `/data`.
7. Reboots.

| Option | Meaning |
|---|---|
| `--yes` | skip the `YES` confirmation |
| `--once` | arm a single boot of the new slot and commit the running slot first (the development flow); commit the new slot by hand after it verifies |
| `--keep-config` | keep the settings overlay (the standard flow); a new build keeps only the settings on its first boot |
| `--dry-run` | parse, extract and print the UBI space calculation; exits 1 if the image would not fit |
| `--slot 1\|2` | force the slot instead of detecting it |

The loader, U-Boot, the active slot, `bdinfo` and the raw `loader` area are
never written; the built image carries no `loader`/`u-boot` sections.

Settings across A/B flashes (the shared `rootfs_data` overlay, the per-build
keep list, the stock-overlay clear) are described in `design.md` and
`features.md`.

## 4. Rollback and recovery

The old slot is untouched and the bootloader selects by commit flags. A
one-shot (`--once`) flash that boots wrong returns to the committed slot on a
power cycle. To commit the running slot: `bcm_bootstate +<N>; reboot`.
`bcm_bootstate` with no arguments prints the booted/reboot partitions,
sequence numbers and commit flags.

**Back to stock.** With SSH enabled on the AP image (`System` → `SSH`), the
guided path is `./install.sh --revert` (`README.md`). It flashes the pinned
stock WR image to the inactive slot **without** `--keep-config`, so
`rootfs_data` is reset and the stock firmware starts from its first-boot
defaults; `--keep-config` here would hand the stock firmware the AP image's
overlay. The manual equivalent:

```sh
scp -O -i <key> \
    vendor/firmware/WR3600E-R82-2.3.15/WR3600E-R82-2.3.15-20250905-191956-sysupgrade.bin \
    tools/flash-custom.sh root@<ap-ip>:/tmp/
ssh -i <key> root@<ap-ip> \
    'sh /tmp/flash-custom.sh --dry-run /tmp/WR3600E-R82-2.3.15-20250905-191956-sysupgrade.bin'
ssh -i <key> root@<ap-ip> \
    'sh /tmp/flash-custom.sh --yes /tmp/WR3600E-R82-2.3.15-20250905-191956-sysupgrade.bin'
```

- **Power cycle to the committed slot** is the first recovery: only a
  `--once` boot falls back automatically. There is **no automatic slot
  fallback** — the Broadcom boot-failure counter
  (`CONFIG_BCM_BOOTSTATE_FALLBACK_SUPPORT`) is not in the shipped U-Boot or
  loader, so a committed slot that hangs on every boot stays selected.
- **Bad saved setting, no reflash:** press the reset button in the boot
  escape window (red internet LED blinking fast, ~5 s after power-on) to
  boot once on a RAM overlay without the saved settings, or hold the reset
  button 2 s or longer on the running unit to clear them. See `features.md`,
  "Settings, firmware updates and reset".
- **U-Boot TFTP recovery (unproven):** both U-Boot builds carry Cudy's
  `custombtn` check — a 3 s reset-button hold *while U-Boot runs* sets a
  recovery flag, then U-Boot runs `tftpboot recovery.bin` from
  `serverip=192.168.1.88` (board name + RSA checked, so only a genuine Cudy
  image is accepted; the stock WR image in `vendor/firmware/` is the
  payload). A hold at power-on with a TFTP server serving a wrongly named
  file shows the request without writing anything.
- **UART:** interrupt U-Boot on `serial0` (115200) and write the stock
  `bootfs1`/`rootfs1` volumes with the `ubi` commands, or commit the old
  slot. On an AP slot UART is not a passwordless root shell: `11_fix_passwd`
  sets a per-unit root password and `ttylogin=1`, and dropbear/console need
  `bdinfo dbg`. On a stock WR slot the WR `login.sh` root shell and the
  IPSec handler (§2) remain.
- **NAND programmer:** last resort; the flash layout is in `hardware.md`.

Do not power-cycle during steps 4–7 of `flash-custom.sh`: the inactive slot
can be left half-written, but the committed old slot stays bootable.

## 5. Files and tools

| File | Purpose |
|---|---|
| `install.sh` | guided stock install and revert (build, login, flash, verify) |
| `image/build.sh` | the build: vendor rootfs → features → SquashFS → two-section FIT |
| `tools/flash-custom.sh` | on-device inactive-slot writer, UBI space preflight, one-shot arm, commit |
| `tools/enable-root.py` | IPSec-channel SSH installer for a stock WR (password or cookie login, `--ipsec-install`); WR-only |
| `tools/collect-device-info.sh` | read-only diagnostics; captures UBI sysfs/volume sizes, rootfs/bootstate |
| `tools/fetch-firmware.sh` | downloads the pinned WR/AP firmware zips, verifies sha256, extracts into `vendor/firmware/`; `--gpl` adds the GPL source drop |

The host tooling is installed by `env-setup.sh` (`u-boot-tools`,
`squashfs-tools`, `device-tree-compiler`, Python 3, and the host-test
`lua5.1`/`proot`).
