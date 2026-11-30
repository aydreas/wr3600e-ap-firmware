module("luci.controller.sshkeys", package.seeall)

function index()
	entry({"admin", "system", "sshkeys"}, cbi("system/sshkeys"), _("SSH"), 90)
end
