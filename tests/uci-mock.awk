# Small uci stand-in for the host-side generator tests: the tests put a
# "uci" script on PATH that runs this with awk -f, one process per call.
#
# Stores the same named sections/options/lists as UCI and rewrites the
# config file in UCI syntax on every change, so a test reads the generated
# config exactly as netifd will. Every call reads the file, so there is no
# staged state and "commit" only rewrites the file. Supports -q, -c DIR and
# show/get/set/delete/add_list/commit; anything else fails with no output.
# A section created by set gets the type "interface". get/set/delete also
# take @type[n], the n-th section of that type; a commit names anonymous
# sections anon<n>.

function load(name,    path, line, n, i, c, q, tok, nt, t, sec, key, val) {
	nsec = 0
	path = confdir "/" name
	while ((getline line < path) > 0) {
		sub(/^[ \t\r\n\v\f]+/, "", line)
		sub(/[ \t\r\n\v\f]+$/, "", line)
		if (line == "" || substr(line, 1, 1) == "#")
			continue
		nt = 0
		n = length(line)
		i = 1
		while (i <= n) {
			while (i <= n && (substr(line, i, 1) == " " || substr(line, i, 1) == "\t"))
				i++
			if (i > n)
				break
			c = substr(line, i, 1)
			if (c == "'" || c == "\"") {
				q = c
				i++
				tok = ""
				while (i <= n && substr(line, i, 1) != q) {
					tok = tok substr(line, i, 1)
					i++
				}
				if (i <= n)
					i++
			} else {
				tok = ""
				while (i <= n && substr(line, i, 1) != " " && substr(line, i, 1) != "\t") {
					tok = tok substr(line, i, 1)
					i++
				}
			}
			t[++nt] = tok
		}
		if (nt == 0)
			continue
		if (t[1] == "config" && nt >= 2) {
			sec = nt >= 3 ? t[3] : "anon" nsec
			if (sec in stype)
				clear(sec)
			else
				order[++nsec] = sec
			stype[sec] = t[2]
			cur = sec
		} else if (cur != "" && (t[1] == "option" || t[1] == "list") && nt >= 2) {
			key = t[2]
			val = nt >= 3 ? t[3] : ""
			if (t[1] == "option")
				setopt(cur, key, val)
			else
				addlist(cur, key, val)
		}
	}
	close(path)
}

function clear(sec,    j) {
	for (j = 1; j <= ocount[sec]; j++)
		delete oval[sec, okey[sec, j]]
	for (j = 1; j <= lcount[sec]; j++)
		dellist(sec, lkey[sec, j], 0)
	ocount[sec] = 0
	lcount[sec] = 0
}

function setopt(sec, key, val) {
	if (!((sec, key) in oval))
		okey[sec, ++ocount[sec]] = key
	oval[sec, key] = val
}

function addlist(sec, key, val) {
	if (!((sec, key) in lnum)) {
		lkey[sec, ++lcount[sec]] = key
		lnum[sec, key] = 0
	}
	lval[sec, key, ++lnum[sec, key]] = val
}

# Removes key from the ordered key list of kind ("o" or "l").
function unorder(sec, key, kind,    j, k, n) {
	n = kind == "o" ? ocount[sec] : lcount[sec]
	k = 0
	for (j = 1; j <= n; j++) {
		if ((kind == "o" ? okey[sec, j] : lkey[sec, j]) == key)
			continue
		k++
		if (kind == "o")
			okey[sec, k] = okey[sec, j]
		else
			lkey[sec, k] = lkey[sec, j]
	}
	if (kind == "o")
		ocount[sec] = k
	else
		lcount[sec] = k
}

function delopt(sec, key) {
	if (!((sec, key) in oval))
		return
	delete oval[sec, key]
	unorder(sec, key, "o")
}

function dellist(sec, key, reorder,    k) {
	if (!((sec, key) in lnum))
		return
	for (k = 1; k <= lnum[sec, key]; k++)
		delete lval[sec, key, k]
	delete lnum[sec, key]
	if (reorder)
		unorder(sec, key, "l")
}

function delsec(sec,    j, k) {
	clear(sec)
	delete stype[sec]
	k = 0
	for (j = 1; j <= nsec; j++)
		if (order[j] != sec)
			order[++k] = order[j]
	nsec = k
}

function joinlist(sec, key,    k, s) {
	s = lval[sec, key, 1]
	for (k = 2; k <= lnum[sec, key]; k++)
		s = s " " lval[sec, key, k]
	return s
}

function save(name,    path, out, j, k, sec, key) {
	path = confdir "/" name
	out = ""
	for (j = 1; j <= nsec; j++) {
		sec = order[j]
		out = out "config " stype[sec] " '" sec "'\n"
		for (k = 1; k <= ocount[sec]; k++) {
			key = okey[sec, k]
			out = out "\toption " key " '" oval[sec, key] "'\n"
		}
		for (k = 1; k <= lcount[sec]; k++)
			out = out listlines(sec, lkey[sec, k], "\tlist " lkey[sec, k] " '", "'\n")
		out = out "\n"
	}
	# The sections end with a blank line; the file ends after the last
	# option line.
	sub(/\n$/, "", out)
	printf "%s", out > path
	close(path)
}

function listlines(sec, key, pre, post,    k, s) {
	s = ""
	for (k = 1; k <= lnum[sec, key]; k++)
		s = s pre lval[sec, key, k] post
	return s
}

function show(spec,    np, p, name, j, k, sec, key, found) {
	np = split(spec, p, ".")
	name = p[1]
	load(name)
	found = 0
	for (j = 1; j <= nsec; j++) {
		sec = order[j]
		if (np >= 2 && sec != p[2])
			continue
		if (np < 3) {
			print name "." sec "=" stype[sec]
			found = 1
		}
		for (k = 1; k <= ocount[sec]; k++) {
			key = okey[sec, k]
			if (np < 3 || key == p[3]) {
				print name "." sec "." key "='" oval[sec, key] "'"
				found = 1
			}
		}
		for (k = 1; k <= lcount[sec]; k++) {
			key = lkey[sec, k]
			if (np < 3 || key == p[3]) {
				printf "%s", listlines(sec, key, name "." sec "." key "='", "'\n")
				found = 1
			}
		}
	}
	return found || np < 2 ? 0 : 1
}

function resolve(sec,    t, n, j, c) {
	t = substr(sec, 2, index(sec, "[") - 2)
	n = substr(sec, index(sec, "[") + 1) + 0
	c = 0
	for (j = 1; j <= nsec; j++)
		if (stype[order[j]] == t && c++ == n)
			return order[j]
	return ""
}

function run(    a, cmd, spec, value, eq, np, p, name, sec, opt) {
	a = 1
	while (a < ARGC && (ARGV[a] == "-q" || ARGV[a] == "-c")) {
		if (ARGV[a] == "-c") {
			if (a + 1 >= ARGC)
				return 1
			confdir = ARGV[a + 1]
			a += 2
		} else {
			a++
		}
	}
	if (a >= ARGC)
		return 1
	cmd = ARGV[a]
	if (a + 1 >= ARGC)
		return 1
	spec = ARGV[a + 1]

	if (cmd == "show")
		return show(spec)

	if (cmd == "commit") {
		load(spec)
		save(spec)
		return 0
	}

	if (cmd != "get" && cmd != "set" && cmd != "delete" && cmd != "add_list")
		return 1

	hasvalue = 0
	eq = index(spec, "=")
	if (eq) {
		value = substr(spec, eq + 1)
		spec = substr(spec, 1, eq - 1)
		hasvalue = 1
	}
	np = split(spec, p, ".")
	if (np < 2)
		return 1
	name = p[1]
	sec = p[2]
	opt = np >= 3 ? p[3] : ""
	load(name)
	if (sec ~ /^@[A-Za-z0-9_-]+\[[0-9]+\]$/) {
		sec = resolve(sec)
		if (sec == "")
			return 1
	}

	if (cmd == "get") {
		if (!(sec in stype))
			return 1
		if (np < 3) {
			print stype[sec]
			return 0
		}
		if ((sec, opt) in oval) {
			print oval[sec, opt]
			return 0
		}
		if ((sec, opt) in lnum) {
			print joinlist(sec, opt)
			return 0
		}
		return 1
	}

	if (cmd == "delete") {
		if (!(sec in stype))
			return 1
		if (np < 3) {
			delsec(sec)
		} else {
			delopt(sec, opt)
			dellist(sec, opt, 1)
		}
		save(name)
		return 0
	}

	if (!hasvalue)
		return 1
	if (!(sec in stype)) {
		order[++nsec] = sec
		stype[sec] = "interface"
	}
	if (np < 3) {
		stype[sec] = value
	} else if (cmd == "set") {
		setopt(sec, opt, value)
		dellist(sec, opt, 1)
	} else {
		delopt(sec, opt)
		addlist(sec, opt, value)
	}
	save(name)
	return 0
}

BEGIN {
	confdir = ENVIRON["UCI_CONFDIR"]
	cur = ""
	exit run()
}
