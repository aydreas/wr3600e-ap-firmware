# Roadmap

What is left to do.

## Not yet exercised on the unit

- Reset button: the 60 s hold, a short press, a press held over from the
  boot escape window, a 2 s hold on a RAM-overlay boot, the blink with the
  LED switch off; the Reset page.
- Port VLAN: a tagged client, the uplink on LAN1, a WAN PVID other than 1.
- Timed Reboot end-to-end; the IGMP page switch.
- The visible but unaudited pages listed at the end of `features.md`.

## Known vendor limitation

- **The vendor zone list has no daylight saving time.** Every System Time
  entry is a fixed offset (`GMT0` for London, `CET-1` for Central Europe),
  while the first web login sets the browser's full zone (e.g.
  `Europe/Vienna`, with DST); a System Time save drops DST, so the clock is
  an hour off in summer. Same on the stock firmware.

## Longer-term / unresolved

- The UART header location is unknown; a captured boot log would settle
  the secure-boot state.
- The U-Boot reset-button TFTP recovery is in both U-Boot builds but
  untested; `flashing.md` describes a test that writes nothing.
- MLO on R82, and OWE/WPA3-Enterprise, are test-gated: they stay hidden
  until a real client/MLD or RADIUS test passes.
- Whether to re-enable `cmagent` (cloud) or a `wan` interface for the
  vendor devices, mesh and wizard panels.
