#!/usr/bin/env python3
"""SSH: the service switch, the root key list and the build's key.

admin/system/sshkeys replaces the blocked vendor SSH page; the panel's SSH
tile opens it. The vendor dropbear init runs SSH under procd from the UCI
dropbear config; its debug-board gate is removed, and dropbear always runs
with password logins off. sshctl-ap sets the enable flag and reloads the
init, writes /etc/dropbear/authorized_keys (dropbear reads no other key
file for root), and runs from the init at boot: it maps the switch of an
older build (/etc/ssh-disabled, which the public image still ships) to the
flag once and keeps password logins off in UCI.

With a public key in AP_SSH_KEY the key is installed for root and in
/etc/ssh-build-key, and SSH starts at every boot: the boot step puts the
image's dropbear config and that key back from the read-only root. Without
one the image has no key and SSH stays off until the SSH page turns it on.
"""

import os
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "lib"))
from patch import Tree  # noqa: E402

# The vendor SSH page stays blocked; the SSH tile opens the key editor.
TILES_REL = "usr/lib/lua/luci/gui_tiles.lua"
TILES_ANCHOR = "return {\n"
TILE = '\t{ section = "system", id = "ssh", url = "admin/system/sshkeys" },\n'
INIT_REL = "etc/init.d/dropbear"
INIT_GATE = '\t[ "$(bdinfo dbg)" == OK ] || return\n\n'
INIT_PASSWORD = '\t[ "${PasswordAuth}" -eq 0 ] && procd_append_param command -s\n'
INIT_BOOT = "boot()\n{\n\tBOOT=1\n\tstart \"$@\"\n}\n"
CONFIG = """config dropbear
\toption enable '%d'
\toption PasswordAuth '0'
\toption RootPasswordAuth '0'
\toption Port '22'
"""


def main():
    t = Tree(__file__)
    t.require("usr/lib/lua/luci/model/cbi/system")
    if '"admin/system/ssh"' not in t.text("usr/lib/lua/luci/forbidden.lua"):
        t.fail("forbidden.lua: the vendor admin/system/ssh route is not blocked")

    t.install("usr/lib/lua/luci/controller/sshkeys.lua",
              t.source("controller.lua"), 0o644)
    t.install("usr/lib/lua/luci/model/cbi/system/sshkeys.lua",
              t.source("model.lua"), 0o644)
    t.install("usr/lib/lua/luci/view/sshkeys/toggle.htm",
              t.source("toggle.htm"), 0o644)
    t.install("usr/lib/lua/luci/view/sshkeys/keys.htm",
              t.source("keys.htm"), 0o644)
    t.install("usr/sbin/sshctl-ap", t.script("sshctl-ap", forbid=(
        b'"$INIT" enable', b'"$INIT" disable')), 0o755)

    t.replace(TILES_REL, TILES_ANCHOR, TILES_ANCHOR + TILE)

    # The vendor init runs dropbear only on debug boards; password logins
    # stay off whatever the config says.
    t.replace(INIT_REL, INIT_GATE, "")
    t.replace(INIT_REL, INIT_PASSWORD, "\tprocd_append_param command -s\n")
    t.replace(INIT_REL, INIT_BOOT,
              INIT_BOOT.replace("\tstart", "\t/usr/sbin/sshctl-ap boot\n\tstart"))
    if "bdinfo" in t.text(INIT_REL):
        t.fail("%s: still asks bdinfo" % INIT_REL)
    link = t.path("etc/rc.d/S19dropbear")
    if not link.is_symlink() or os.readlink(link) != "../init.d/dropbear":
        t.fail("etc/rc.d/S19dropbear: does not link to ../init.d/dropbear")
    t.vendor("etc/config/dropbear", require=(b"config dropbear",))

    key_file = os.environ.get("AP_SSH_KEY", "")
    for rel in ("etc/dropbear/authorized_keys", "root/.ssh",
                "etc/ssh-disabled", "etc/ssh-build-key"):
        if t.path(rel).exists():
            t.fail("%s: already present in the vendor tree" % rel)
    if key_file:
        key = pathlib.Path(key_file).read_bytes()
        if b"PRIVATE KEY" in key:
            t.fail("AP_SSH_KEY is a private key: %s" % key_file)
        t.install("etc/dropbear/authorized_keys", key, 0o600)
        t.install("etc/ssh-build-key", key, 0o644)
    else:
        t.install("etc/ssh-disabled", b"", 0o644)
    t.install("etc/config/dropbear", (CONFIG % (1 if key_file else 0)).encode(),
              0o644)

    t.commit()


if __name__ == "__main__":
    main()
