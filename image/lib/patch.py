"""Exact-anchor patching of a rootfs work tree.

A feature's install.py builds one Tree, stages its edits and installs, and
calls commit(). Every anchor and source check runs before commit() writes
anything, so a vendor tree that differs fails the build instead of producing
a partially patched image.
"""

import os
import pathlib
import re
import sys

LUA_BYTECODE = b"\x1bLuaQ"

# Visible text stays free of interface names, config paths and daemon names,
# and describes saved settings as lasting.
UI_TEXT_FORBIDDEN = re.compile(
    r"br-lan|br-vlan|\beth[0-9]|\bwl[0-9]|network\.[a-z]|lan_dhcp|/etc/|/usr/|"
    r"uhttpd|netifd|dropbear|\bproto\b|RAM overlay|temporar|"
    r"until (the next )?(boot|reboot)|power cycle|system log",
    re.IGNORECASE)
TRANSLATE_RE = re.compile(r'translatef?\(\s*"((?:[^"\\]|\\.)*)"')


class Tree:
    def __init__(self, install_py):
        self.src = pathlib.Path(install_py).resolve().parent
        self.name = self.src.name
        if len(sys.argv) != 2:
            raise SystemExit("usage: %s <rootfs-dir>" % install_py)
        self.root = pathlib.Path(sys.argv[1])
        if not (self.root / "etc/rc.common").is_file():
            self.fail("%s does not look like an AP rootfs" % self.root)
        self._texts = {}
        self._writes = []

    def fail(self, message):
        raise SystemExit("%s: %s" % (self.name, message))

    # Sources in the feature directory.

    def source(self, name, require=(), forbid=(), start=None):
        path = self.src / name
        if path.is_symlink() or not path.is_file():
            self.fail("%s: missing source file" % path)
        data = path.read_bytes()
        if start is not None and not data.startswith(start):
            self.fail("%s: does not start with %r" % (name, start))
        for token in require:
            if token not in data:
                self.fail("%s: missing %r" % (name, token))
        for token in forbid:
            if token in data:
                self.fail("%s: contains %r" % (name, token))
        return data

    def check_ui_text(self, name):
        """Fails on technical wording in a source's translated strings."""
        text = self.source(name).decode("utf-8")
        for message in TRANSLATE_RE.findall(text):
            hit = UI_TEXT_FORBIDDEN.search(message)
            if hit:
                self.fail("%s: technical text %r in %r"
                          % (name, hit.group(0), message))

    def script(self, name, require=(), forbid=()):
        return self.source(name, require, forbid, start=b"#!/bin/sh\n")

    def init_script(self, name, require=(), forbid=()):
        return self.source(name, require, forbid,
                           start=b"#!/bin/sh /etc/rc.common\n")

    def service(self, name, require=(), forbid=()):
        """Installs <name>.init as etc/init.d/<name> with the etc/rc.d links
        that its START (and STOP, if set) give."""
        data = self.init_script(name + ".init", require, forbid)
        self.install("etc/init.d/" + name, data, 0o755)
        for var, prefix in ((b"START", "S"), (b"STOP", "K")):
            found = re.findall(rb"^" + var + rb"=([0-9]+)$", data, re.M)
            if len(found) > 1 or (var == b"START" and not found):
                self.fail("%s.init: %d %s lines, expected one"
                          % (name, len(found), var.decode()))
            if not found:
                continue
            link = "%s%s%s" % (prefix, found[0].decode(), name)
            for other in self.path("etc/rc.d").glob(prefix + "*" + name):
                if (re.match(r"%s[0-9]+%s$" % (prefix, re.escape(name)),
                             other.name) and other.name != link):
                    self.fail("etc/rc.d/%s: already links %s" % (other.name, name))
            self.link("etc/rc.d/" + link, "../init.d/" + name)

    # The work tree.

    def path(self, rel):
        return self.root / rel

    def require(self, *rels):
        for rel in rels:
            if not self.path(rel).exists():
                self.fail("%s: missing %s" % (self.root, rel))

    def vendor(self, rel, require=()):
        """Returns a vendor file that is replaced, after checking it."""
        path = self.path(rel)
        if path.is_symlink() or not path.is_file():
            self.fail("%s: expected a regular file" % rel)
        data = path.read_bytes()
        for token in require:
            if token not in data:
                self.fail("%s: vendor file lacks %r" % (rel, token))
        return data

    def bytecode(self, rel, require=()):
        data = self.vendor(rel, require)
        if not data.startswith(LUA_BYTECODE):
            self.fail("%s: not the vendor Lua bytecode" % rel)
        return data

    def canonical(self, rel):
        """The path relative to the root with symlinked directories resolved."""
        root = self.root.resolve()
        path = (root / rel).resolve()
        try:
            return str(path.relative_to(root))
        except ValueError:
            self.fail("%s resolves outside the work tree" % rel)

    def glob(self, pattern):
        """Distinct files matching pattern, symlinked directories folded."""
        found = sorted({self.canonical(str(p.relative_to(self.root)))
                        for p in self.root.glob(pattern)})
        if not found:
            self.fail("no files match %s" % pattern)
        return found

    def text(self, rel):
        rel = self.canonical(rel)
        if rel not in self._texts:
            data = self.vendor(rel)
            if data.startswith(LUA_BYTECODE):
                self.fail("%s: Lua bytecode, expected plaintext" % rel)
            self._texts[rel] = data.decode("utf-8")
        return self._texts[rel]

    def set_text(self, rel, text):
        self.text(rel)
        self._texts[self.canonical(rel)] = text

    def replace(self, rel, old, new, count=1):
        text = self.text(rel)
        rel = self.canonical(rel)
        found = text.count(old)
        if found != count:
            first = old.strip().splitlines()[0] if old.strip() else repr(old)
            self.fail("%s: anchor %r occurs %d times, expected %d"
                      % (rel, first, found, count))
        self._texts[rel] = text.replace(old, new)

    def replace_between(self, rel, start, end, new):
        """Replaces start..end (inclusive) with new; each marker occurs once."""
        text = self.text(rel)
        rel = self.canonical(rel)
        if text.count(start) != 1 or text.count(end) != 1:
            self.fail("%s: markers not found exactly once" % rel)
        a = text.index(start)
        b = text.index(end) + len(end)
        if b <= a:
            self.fail("%s: markers out of order" % rel)
        self._texts[rel] = text[:a] + new + text[b:]

    def install(self, rel, data, mode):
        if isinstance(data, str):
            data = data.encode("utf-8")
        path = self.path(rel)
        if path.is_symlink() or (path.exists() and not path.is_file()):
            self.fail("%s: expected a regular file" % rel)
        self._writes.append(("file", rel, data, mode))

    def link(self, rel, target):
        path = self.path(rel)
        if path.exists() and not path.is_symlink():
            self.fail("%s: exists and is not a symlink" % rel)
        self._writes.append(("link", rel, target, None))

    def remove(self, rel):
        self._writes.append(("remove", rel, None, None))

    def commit(self):
        for rel, text in self._texts.items():
            path = self.path(rel)
            mode = path.stat().st_mode & 0o7777
            path.write_bytes(text.encode("utf-8"))
            path.chmod(mode)
        for kind, rel, data, mode in self._writes:
            path = self.path(rel)
            if kind == "remove" or path.is_symlink():
                if path.is_symlink() or path.exists():
                    path.unlink()
            if kind == "file":
                path.parent.mkdir(parents=True, exist_ok=True)
                tmp = path.with_name("." + path.name + ".tmp")
                tmp.write_bytes(data)
                tmp.chmod(mode)
                os.replace(tmp, path)
            elif kind == "link":
                path.symlink_to(data)
