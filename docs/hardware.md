# Cudy AP3600 and WR3600E hardware reference

The image runs the Cudy AP3600 (R92 board) access-point userland, with its
own kernel and modules, on a Cudy WR3600E V1.0 (R82 board). The two boards
share a platform; the hardware they do not share is what this reference
records.

Artefacts this is drawn from:

| File | Device | Board | FW |
|---|---|---|---|
| `m_upgrade_AP3600-R92-2.5.11-20260706-091755-sysupgrade_96555.zip` | AP3600 (BE3600 ceiling AP) | R92 | 2.5.11 |
| `m_upgrade_WR3600E-R82-2.3.15-20250905-191956-sysupgrade_84617.zip` | WR3600E (BE3600 router) | R82 | 2.3.15 |
| `GPL_for_BE3600_bcm6764-20250807.tar.gz` | GPL drop (R69, R77, R82, R92, R104) | — | — |

---

## 1. Summary

1. **Same platform, same software base.** Both devices use the BCM6764 A0
   (4× Cortex-A7) with the same RAM configuration, the same NAND
   controller, the same two integrated Wi-Fi 7 radios, and byte-identical
   Wi-Fi board NVRAM. Both build from the same Broadcom BSP (`5.04L.04p3`,
   WLAN `23.D2.D1`), the same build profile, and the same kernel config.
   The Ethernet driver `bcm_enet.ko` is byte-identical, and both kernels
   contain the drivers for *both* boards' Ethernet hardware.
2. **The real hardware difference is the Ethernet subsystem:**
   - **AP3600:** two ports. One 1 GbE port on the SoC-internal GPHY, and
     one 2.5 GbE port through an external **Motorcomm YT8821C** PHY on
     SerDes 1. Plus a GPIO-controlled **PoE pass-through** output.
   - **WR3600E:** both SoC paths above are disabled. An **external SF2-type
     switch** with 4 integrated GbE PHYs connects to SerDes 0 at
     **2500Base-X** and provides 1× WAN + 3× LAN.
3. **Smaller differences:** buttons (the WR3600E adds WPS and moves reset
   from GPIO 29 to 39), LEDs (3 status LEDs vs. 9 per-function LEDs), and
   USB (enabled in the WR3600E DT, but with no driver or port in practice).
4. **The OS identifies the board solely from the DT `model` string**
   (`Broadcom BCM96764/R92` or `/R82`); no hardware strap or ID is read.
   The board-specific hardware description lives in the device tree plus a
   small board DB (`/etc/board-db/boards/R9x|R8x`). The image therefore
   runs the AP userland and kernel on the WR3600E R82 device tree; the
   build is described in `design.md`.

---

## 2. Firmware container format

Both `.bin` files have the same layout: a Broadcom **pkgtb**, which is a
U-Boot FIT/flattened device tree, followed by a Cudy trailer.

```
<pkgtb FIT>  description = "R92" | "R82"
 ├─ loader         2 MiB   raw NAND boot area: SPL/TPL (+DPFE), several redundant copies
 ├─ u-boot         nested FIT (external data): ATF (0x4000) · U-Boot 2019.07 (0x1000000) · fdt_96764SV1
 ├─ bootfs         nested FIT (external data): kernel 4.19.294, LZMA (0x108000) · fdt_96764SV1
 └─ nand_squashfs  SquashFS 4.0, xz, 256 KiB blocks
 config conf_6764_a0+_nand_squashfs:
   compatible = "flash=nand;chip=6764;rev=a0+;ip=ipv6,ipv4;ddr=ddr3,ddr4;fstype=squashfs"
<trailer, 514 bytes>
   16 B  zero padding
  256 B  RSA-2048 signature (U-Boot reads it at fit_totalsize+16, length 0x100)
    8 B  zero
    …    OpenWrt fwtool metadata JSON: {"supported_devices":["R92"], …, "board":"R92"}
    …    fwtool "FWx0" footer
```

The FIT configuration `compatible` string is identical on both devices.
The two images differ only in the FIT `description` and the trailer's
`supported_devices` and `board` fields.

The kernel DTB inside `bootfs` is byte-identical to the U-Boot control DTB
inside `u-boot` on each device. So U-Boot and Linux see the same hardware
description.

---

## 3. Shared platform

| Item | Value |
|---|---|
| SoC | Broadcom BCM6764, rev A0 (`brcm,bcm96764`; `BRCM_CHIP=6764`, `BRCM_CHIP_REV="A0"`) |
| CPU | 4× ARM Cortex-A7, GICv2 (`arm,cortex-a7-gic`), PSCI 0.2 via SMC, ATF at 0x4000. Vendor rates it 2.0 GHz. `isolcpus=3` on the kernel command line reserves CPU3 for networking or Wi-Fi offload |
| RAM | `memory_controller { memcfg = <0x142f>; }`, decoded with `spl_ddrinit.h`: speed index 15 = DDR3-1866 (933 MHz, 13-13-13), device width ×16, total size code 4 = **512 MB**, SSC profile 1. Vendor states 512 MB DDR3L. The DT `memory@0` node (128 MB) is a placeholder the bootloader overwrites |
| Boot flash | Parallel NAND on `brcmnand v7.1` (`nand-on-flash-bbt`), with UBI on top. Vendor states 128 MB |
| Wi-Fi | Two integrated radios on the SoC's virtual PCIe: `vpcie@0` devid 0x603b and `vpcie@1` devid 0x6038. The external `pcie@0` is disabled on both. NVRAM: `sb/0` = 5 GHz (devid 0x6040, `aa5g=0x3`, tx/rxchain 0x3 → 2×2); `sb/1` = 2.4 GHz (devid 0x6038, `aa2g=0x3` → 2×2). UBUS has masters `WIFI0/1` and `MLO0/1` (MLO hardware) |
| Wi-Fi NVRAM | `/etc/wlan/nvram/96764SV1.nvm` is **byte-identical** on both. It includes boardtype 0x0acf, boardrev 0x1104, the PA coefficients `pa5ga0`, and the FEM switch-control maps. Per-unit PA calibration is applied from a file at first boot after factory reset (`nvram_pa_check_update`) |
| Crypto | SPU crypto and FlexRM (4 channels), iProc RNG200, BCA TRNG |
| UART | `serial0` PL011 at 0xff812000, `console=ttyAMA0,115200`, on pins 64 (RX) and 65 (TX). `serial1` PL011 on pins 32 and 2 is also enabled. The header location on the PCB is unverified |
| Other | Watchdog (80 s), dying-gasp, thermal sensor, PMC 3.2. I²C0 and I²C1 are disabled. The eMMC controller node is present and the pinmux is defined |
| BSP | `5044p3GW_WL23D2D1GA_WLMLO1651633 (BSPv1W13)`, image version `5.04L.04p3` |
| Kernel | Linux 4.19.294, built with gcc 10.3.0 from Buildroot 2021.02.4. The OpenWrt 21.02 fork targets `brcmbca/bcm96764` |

---

## 4. Ethernet: the decisive difference

### 4.1 AP3600 (R92)

```
                  BCM6764 internal SF2 switch ("bcmsw")
                 ┌──────────────────────────────────────────┐
 RJ45 (1 GbE) ───┤ port_gphy  (p0) ── internal EGPHY        │  status okay
                 │ port_sgmii0 (p5) ── serdes0              │  disabled
 RJ45 (2.5 GbE)──┤ port_sgmii1 (p6) ── serdes1 (10GAE core1)│  okay
   PoE-in        │        └─ phy_cascade1: YT8821C @MDIO 1   │  shared ref clk 80 MHz
                 │           reset GPIO 24 (active low)     │
                 │ port_imp (p8) ── systemport → CPU        │
                 └──────────────────────────────────────────┘
 GPIO 11 ── gpio-export "poe_passthrough" (output, default 0) → PoE-out enable
```

- Board DB `R92/1lan1wan`: `ethernetPortOrder 'eth0 eth1'`, LAN = `eth0`,
  WAN (uplink) = `eth1`, labels `ETH1,ETH0`.
- MACs: `port_gphy` takes `bdinfo@0xde00`. `port_sgmii1` takes
  `bdinfo@0xde00 + 1`.
- The uplink `eth1` is the 2.5 GbE YT8821C port and serves as PoE-in; `eth0`
  is the 1 GbE port with PoE-out. This matches the vendor description
  "2.5G PoE in, Gigabit PoE out" but is not physically confirmed.
- `/etc/init.d/poe_passthrough` writes `system.@system[0].poe_passthrough`
  to `/sys/class/gpio/poe_passthrough/value`. The same script optionally
  starts `/usr/bin/poe_passthrough`.

### 4.2 WR3600E (R82)

```
                  BCM6764 internal SF2 switch ("bcmsw")
                 ┌──────────────────────────────────────────────┐
                 │ port_gphy  (p0) ── internal EGPHY            │  disabled
                 │ port_sgmii1 (p6) ── serdes1                  │  disabled
                 │ port_sgmii0 (p5) ── serdes0 (10GAE core0) ───┼──┐ 2500Base-X, 2.5G forced
                 │ port_imp (p8) ── systemport → CPU            │  │ TX/RX polarity inverted
                 └──────────────────────────────────────────────┘  │ "phy-extswitch", link=<ext sw>
                                                                   │
                  External SF2-type switch ("brcm,bcmbca-extsw", unit 1)
                 ┌──────────────────────────────────────────────┐  │
                 │ port_ext_imp (p8, management) ───────────────┼──┘  extswsgmii_addr = 6
 LAN3 ───────────┤ port_ext_gphy0 (p0) ── EGPHY @0               │  switch-reset GPIO 24 (active low)
 LAN2 ───────────┤ port_ext_gphy1 (p1) ── EGPHY @1               │
 LAN1 ───────────┤ port_ext_gphy2 (p2) ── EGPHY @2               │
 WAN  ───────────┤ port_ext_gphy3 (p3) ── EGPHY @3               │
                 └──────────────────────────────────────────────┘
```

- Board DB `R82/3lans1wan`: `ethernetPortOrder 'eth2 eth1 eth0 eth3'`,
  LAN = `eth2 eth1 eth0`, WAN = `eth3`.
- MACs: ext_gphy0–2 take `bdinfo@0xde00`. ext_gphy3 (WAN) takes
  `bdinfo@0xde00 + 1`.
- The GPL source comment on the IMP port reads
  `sf2_ext.p8 <--> root.p5 when P8_SGMII_SEL=1`.
- **Switch part number: unconfirmed.** Neither the DT, the GPL tree nor
  `bcm_enet.ko` names the chip. A Broadcom 4-GPHY switch with a 2.5G SGMII
  uplink, such as the BCM53134, fits the description, but board photos or
  the FCC ID internal photos are needed to confirm.
- All four WR3600E ports are 1 GbE; the SoC↔switch trunk runs at 2.5 Gb/s.
  Vendor: 4× Gigabit (1 WAN + 3 LAN).
- `hndnvram.sh` has R82-specific handling: it removes the WAN interface
  from `lan_ifnames`, and it sets the 5 GHz `sb/0/tempthresh` to 108.

### 4.3 Driver coverage

| Component | AP3600 image | WR3600E image |
|---|---|---|
| `bcm_enet.ko` (SF2, external switch, SerDes, PHY layer) | present | **identical** |
| YT8821C PHY driver (`yt8821_init`, `YT8821C` strings in kernel `Image`) | present | present |
| External-switch support (`PORT_TYPE_SF2_SW`, `extsw_*`, `phy-extswitch`) | present | present |
| `vlan.ko` (cvlan proc + netfilter hooks) | 10,620 B | 8,776 B; differs |
| `archer.ko`, `dhd.ko`, `hnd.ko`, `wlshared.ko`, `bcm_pcie_hcd.ko`, `bcmvlan.ko`, `bcmlibs.ko`, `emf.ko`, `igs.ko` | present | **identical** |
| `config-4.19` (GPL, per board) | present | **identical** |
| Broadcom build profile `/etc/96764GW_WL23D2D1GA_WLMLO` | present | **identical** |

Either kernel can drive either board's Ethernet. The DT alone selects the
topology.

### 4.4 VLAN path through the cascaded switches

Both boards use the SoC-internal SF2 switch ("bcmsw"). The AP exposes its
two ports directly from that switch. The WR enables only one internal port
(p5 → SerDes0) and attaches a second, external SF2-class switch (DT
`brcm,bcmbca-extsw`, addressed as unit 1) that fans out to the four RJ45
ports. VLAN traffic on the WR therefore crosses two forwarding domains.

The stock WR switch tables on unit 1, read with `ethswctl`, are:

| Unit/port | `pdefvlan` (PVID) | `pbvlanmap` (port-based VLAN) |
|---|---|---|
| 1/p0–p2 (LAN3/2/1) | 0x0001 | 0x0107 → ports 0,1,2 + IMP p8 |
| 1/p3 (WAN) | 0x0001 | 0x0108 → port 3 + IMP p8 |
| 1/p8 (IMP → SoC) | 0x0001 | 0x01ff → all ports |

The four ports are exposed as separate netdevs (`eth0`–`eth3`; WAN is `eth3`
with the second MAC). WAN/LAN separation uses those port-based groups, not
802.1Q. Between the two switches the driver uses Broadcom's lightstacking
tag (port identity) by default: `_port_sf2_port_init()` programs
`REG_LIGHTSTACK_CTRL` when `swtag_use_pvid` is clear, and the internal stack
port runs in `BCM_ENET_SYSPORT_MODE_STACKED_BRCM_SW`.

The alternative is `extswtag-use-pvid`, which the driver bindings describe
as "external switch uses vlan tag to identify ports on external switch". It
sets `swtag_use_pvid` on the port and switches the sysport to
`..._STACKED_VLAN_SW`. The WR DT does not set the property, and the per-port
PVID/tag programming under `SW53134_USE_VLAN_TAG` in `sf2_with_switch.c` is
compiled out in the GPL source.

The vendor's per-interface VLAN policy is separate from the switch tables.
`echo ifname=<vid>:<policy>:<policy> > /proc/net/cvlan` feeds `vlan.ko`
(proc file plus netfilter local-in/out/forward hooks); `bcmvlan.ko`
provides the VLAN device and rule tables. AP `setup_vlan()` maps each SSID
to `<uci vlan>:5:3` and LAN ports to `9:4:2`.

Programming unit-1 PVID/PBVLAN/802.1Q is **not viable** on this switch: the
tables read back correctly but the hardware does not forward the untagged
home path, which cuts management. The image therefore leaves unit 1
untouched, keeps all ports softswitched (all frames reach the SoC), and
does every VLAN with Linux bridges and VLAN netdevs. See `design.md`.

---

## 5. Buttons, LEDs and GPIO map

All LEDs are active-low parallel LEDs on the LED controller
(crossbar/pinmux). Buttons are polled `gpio-keys` (20 ms).

| GPIO / pin | AP3600 (R92) | WR3600E (R82) |
|---|---|---|
| 10 | LED `oem:green:status` (legacy `wl0-led`) | LED `oem:green:wifi5g` (`wl1-led`) |
| 11 | `poe_passthrough` output (gpio-export) | LED `oem:green:lan2` |
| 12 | — | button **WPS** (KEY_WPS_BUTTON) |
| 13 | — | LED `oem:green:lan3` |
| 15 | — | LED `oem:green:wan` |
| 22 | — | LED `oem:green:internet` |
| 24 | YT8821C **PHY reset**, active low | external switch **reset**, active low |
| 28 | LED `oem:green:red` | — |
| 29 | **button reset** | LED `oem:red:internet` |
| 30 | — | LED `oem:green:lan1` |
| 36 | — | LED `oem:green:status` |
| 38 | LED `oem:green:blue` (legacy `wl1-led`) | LED `oem:green:wifi` (`wl0-led`) |
| 39 | — | **button reset**, active low |
| 66, 67 | — | `usb0_pwr` pinmux |

Two pins swap roles between the boards: GPIO 11 is the PoE-out enable on the
AP but an LED on the WR, and the reset button moves from GPIO 29 (AP) to
GPIO 39 (WR). AP3600 pins 28, 38 and 10 (red, blue, green) form one RGB
status LED.

The bootloaders differ in the same way. The U-Boot/SPL `CONFIG_SYSTEM_LED`
is `"10,28,38,11"` on the AP, so the AP U-Boot also pulses GPIO 11, the
PoE-out enable. On the WR it is `"36,10,11,13,15,22,29,30,38"`.

The DT `config { reset_led = "oem:green:internet"; system_led =
"oem:green:status"; }` is the same on both, even though the AP has no
"internet" LED.

---

## 6. USB

- **WR3600E DT:** `usb0_xhci` and `usb_ctrl` are `okay`, with
  `xhci-enable`, `pwron-bias-pull-up` and the `usb0_pwr` pinmux.
- **AP3600 DT:** both are disabled.
- The WR3600E rootfs ships no USB host or storage modules, and Cudy's spec
  page lists no USB. Treat the WR3600E as having **no usable USB**; the DT
  enable is most likely carried over from the WR3600/WR3600H family
  template.

---

## 7. Boot chain and flash layout

### 7.1 Boot chain

```
BootROM → loader (SPL/TPL + DDR PHY FW) → ATF → U-Boot 2019.07 → Linux (bootfs FIT) → SquashFS rootfs + UBIFS overlay
```

### 7.2 Component comparison

| Component | AP vs. WR |
|---|---|
| loader (2 MiB) | Same structure, and the embedded SPL DTB is identical ("Broadcom BCM96764 Reference Board"). Only differences: the compiled-in boot-LED list and the build timestamps |
| ATF | TF-A lts-v2.8.0, same size (0x703d). Differs only in the build-stamp strings |
| U-Boot | Same code base. Differs in `CONFIG_BOARD_NAME` (`R92`/`R82`), the LED list and the control DTB. The `OEM_BOOT` version is **9** in the AP image and **6** in the WR image |
| Kernel | Same version (4.19.294), same per-board `config-4.19`, same decompressed size (13,959,600 B), but **not byte-identical**: a source-level BSP delta between the 2.3.15 and 2.5.11 snapshots. The image pairs the AP kernel with the AP modules, so this delta does not cause a mismatch |
| Kernel modules | 12 of 170 common modules differ; 158 are byte-identical, including `bcm_enet`, `dhd`, `archer`, `hnd`, `wlshared`, `bcmvlan`, `emf` and `igs`. AP-only: `l2portal`, `xt_bpf`, `xt_string` |
| Kernel DTB | Differs as described in §4–§6 |

### 7.3 UBI volume layout

From the GPL `linux_nonubifs.ubinize`, identical for R82 and R92. The A/B
(dual-bank) layout is visible here:

```
vol 1  metadata1     static
vol 3  bootfs1       static   ← bootfs FIT (kernel + DTB)
vol 4  rootfs1       dynamic  ← SquashFS
vol 5  bootfs2       static
vol 6  rootfs2       dynamic
vol 7  uboot1        static   ← u-boot FIT
vol 8  uboot2        static
vol 15 rootfs_data   dynamic, autoresize (overlay)
```

At runtime the rootfs also mounts three additional UBI volumes on the NAND
path, created by `etc/init.d/mount-data.inc`; the factory
`linux_nonubifs.ubinize` layout above does not include them:

| ID | Name | Default size | Mount / purpose |
|---|---|---|---|
| 10 | `data` | 20 MiB | `/data`: licenses, `pa_cal.sh`, `.wlsromcustomerfile.nvm`, `.kernel_nvram.setting`, `.user_nvram.setting` |
| 11 | `defaults` | 8 MiB | `/mnt/defaults`, read-only factory defaults |
| 12 | `misc` | 0 (U-Boot env override) | `/mnt/misc`, crash logs |
| 15 | `rootfs_data` | 20 MiB | overlay; preinit fallback creates it at ID 20 if absent |

The sizes can be overridden by `/proc/environment/<name>_vol_size`. `/data`
is a separate volume, so `jffs2reset` (and `flash-custom.sh`) does not clear
it; per-unit calibration and licenses live there.

The `autoresize` comment in `linux_nonubifs.ubinize` is not backed by a
`vol_flags=autoresize` line in the GPL file, and the preinit fallback
creates `rootfs_data` with `ubimkvol` without `-a`. Treat 20 MiB as the
baseline and read the actual volume size and free PEBs on the unit before
flashing.

The `loader` is written to a raw MTD area outside UBI. The `bdinfo`
partition holds per-unit data: MAC at offset 0xDE00, model, country code,
and WireGuard/cloud keys (read via `/usr/bin/bdinfo`).

---

## 8. Gates on flashing

| Gate | Where | What it checks |
|---|---|---|
| U-Boot recovery (reset button → `tftpboot recovery.bin`, or U-Boot httpd) | U-Boot | Board name from the image vs. the compiled-in `R92`/`R82` (`firmware name error`), then RSA-2048 over the FIT (`firmware rsa verify error`) |
| sysupgrade / web upgrade | `/lib/upgrade/platform.sh` → `/sbin/oem-check -b <board> -t -f <img>` | Same board-name and RSA checks, plus `fwtool_check_image` on the trailer's `supported_devices` and `fw_version_check`, which refuses images below 2.3.10 |
| Boot-time | U-Boot | FIT images carry only SHA-256 `hash-1` nodes; there are no `signature` nodes, so only integrity is checked at boot, not authenticity. `CONFIG_FIT_SIGNATURE=y` is compiled in but has no key to enforce |

The board name used by `oem-check` is the FIT `description`, not the trailer
metadata, so mutating the trailer is not a bypass; changing the FIT
description or any byte inside the FIT fails RSA.

The same RSA public key (2048-bit modulus) is embedded in the AP U-Boot,
the WR U-Boot and both `oem-check` binaries. A **genuine** image of either
board is cryptographically valid on the other and is rejected only by the
board-name string check; **any modified image fails RSA**, because only
Cudy holds the private key. Getting modified firmware onto either device
therefore needs a root shell (to write UBI volumes directly with
`ubiupdatevol`), UART access to U-Boot, or an external NAND programmer. The
root-shell path on a stock WR, and the A/B flash procedure, are in
`flashing.md`.

The image is written with `tools/flash-custom.sh`, which writes the UBI
volumes directly and adds no Cudy trailer. A genuine image's sysupgrade
rewrites `loader` and `uboot` only when its `OEM_BOOT` exceeds the installed
one (AP 9 > WR 6); `flash-custom.sh` touches neither, so the WR bootloader
and its R82 recovery stay in place.

---

## 9. Userland differences that matter to the image

The hardware is shared; the two stock userlands are not interchangeable.
The points that matter to the AP-userland-on-R82 image:

- **Board identity.** Stock `98-board` maps R82 → role `router` and
  R92 → `ap`. The image runs on the R82 device tree with the WR
  `R82/3lans1wan` board DB copied in, and its first-boot defaults set
  `system.board.type='ap'`, `ports='4'` and the four-port labels, so it
  presents the R82 four-port board as an AP. See `design.md`.
- **First-boot board defaults.** The AP `99_oem` describes a two-port board
  (`ports=2`, `wan_phy=1`, `lan_phy=0`, MAC from `eth1`); on R82 the board
  has four ports on the external switch and the WAN is `eth3`. The image
  makes the AP `99_oem` NVRAM copy a no-op, so the WR NVRAM and factory base
  MAC are kept, and drops the AP default that would open the SSIDs, so the
  unit keeps its factory key. See `design.md`.
- **`/data` NVRAM.** `/data` is a shared UBI volume holding calibration,
  licenses and the Wi-Fi NVRAM. `flash-custom.sh` never touches it, so
  calibration survives a reflash. `hndnvram.sh` carries the R82 handling
  noted in §4.2.
- **LEDs and buttons.** The WR LED names and GPIOs (§5) differ from the
  AP's; the image drives them with its own `ap-leds` daemon and uses the WR
  reset button (GPIO 39). See `design.md`.

The root-shell and SSH paths, and the differences in the web RPC surface
between the two userlands, are in `flashing.md` and `features.md`.

---

## 10. Open hardware questions

1. Part number of the WR3600E external switch (board photo or FCC internal
   photos).
2. UART header location and pinout on both boards. A full boot log would
   also settle the bootloader's handling of the board name and the
   Broadcom BootROM secure-boot state (OTP-fused; there is no sign of a
   signed loader in the images, but this is not confirmed on a unit).
3. NAND part and size, from the UART log or `/proc/mtd` on a running unit.
4. Physical confirmation of the AP3600 port mapping (eth1 = 2.5G PoE-in,
   eth0 = 1G PoE-out).
5. Whether the WR3600E PCB carries an unpopulated USB footprint.
6. U-Boot TFTP/httpd recovery is untested on hardware.

---

## 11. Repository layout and reproducing the extraction

```
vendor/downloads/                the pinned sysupgrade zips and GPL tarball
vendor/firmware/AP3600-R92-2.5.11/   unpacked AP3600 image
vendor/firmware/WR3600E-R82-2.3.15/  unpacked WR3600E image
  <name>.bin                     original sysupgrade image
  pkgtb.dts                      outer FIT (pkgtb) header, data blobs stripped
  loader.bin                     2 MiB loader (SPL/TPL)
  uboot/{atf,uboot,fdt_96764SV1} contents of the u-boot FIT
  bootfs/{kernel,fdt_96764SV1}   contents of the bootfs FIT (kernel is LZMA)
  Image                          decompressed kernel
  kernel.dts                     decompiled, sorted kernel/U-Boot device tree
  trailer.bin                    Cudy trailer (RSA signature + fwtool metadata)
  rootfs/                        SquashFS contents (device nodes skipped)
vendor/gpl/21.02/                GPL source tree (OpenWrt 21.02 + Broadcom BSP)
tools/extract.sh                 recreates one vendor/firmware/<dir> from a sysupgrade zip/bin
tools/fetch-firmware.sh          fetches/verifies the pinned zips; --gpl adds the GPL drop
tools/fitx.py                    extracts images from FITs with external data
```

The external tools (`dtc`, `dumpimage`, `unsquashfs`, `ubireader`, `jq`)
are installed by `env-setup.sh`. The two pinned firmware versions can be
re-fetched and re-extracted with:

```sh
tools/fetch-firmware.sh          # download, verify sha256, extract
tools/fetch-firmware.sh --gpl    # also fetch and extract the GPL source drop
tools/fetch-firmware.sh --force  # re-download and re-extract
```

To add a new firmware version:

```sh
tools/extract.sh vendor/downloads/m_upgrade_<MODEL>-<BOARD>-<VER>-...zip vendor/firmware/<MODEL>-<BOARD>-<VER>
diff -u vendor/firmware/AP3600-R92-2.5.11/kernel.dts vendor/firmware/WR3600E-R82-2.3.15/kernel.dts
```

The readable per-board DTS sources are in
`vendor/gpl/21.02/target/linux/brcmbca/bcm96764/{R82,R92}/96764SV1.dts`.
U-Boot per-board configs are in
`vendor/gpl/21.02/package/extra/bcm/src/bcm-bootloader/bootloaders/u-boot-2019.07/configs/{R82,R92}/bcm96764_defconfig`.

---

## Sources (web)

- Cudy WR3600E product page: <https://cudy.com/products/wr3600e-1-0>
- Cudy AP3600 product page: <https://www.cudy.com/products/ap3600-1-0>
- Cudy WR3600E downloads: <https://www.cudy.com/en-apac/pages/download-center/wr3600e-1-0>
- Cudy AP3600 downloads: <https://www.cudy.com/en-apac/pages/download-center/ap3600-1-0>
- GPL source drop: <https://drive.google.com/file/d/18o_wMz3uRBr3LhtK7jCZOIvT6bwwjewO/view>
- Tom's Hardware, WR3600E review: <https://www.tomshardware.com/networking/routers/cudy-wr3600e-wi-fi-7-router-review>
- Powertec AP3600 listing: <https://powertec.com.au/cudy-be3600-wi-fi-7-ceiling-ap-dual-band/>
- Galaxus AP3600 listing: <https://www.galaxus.ch/en/s1/product/cudy-be3600-wi-fi-7-25g-access-point-2882-mbits-access-points-49840196>
- Broadcom BCM53134 product brief (comparison only): <https://docs.broadcom.com/doc/12381556>
- OpenWrt forum, WR3600 support thread: <https://forum.openwrt.org/t/support-for-cudy-wr3600/217750>
