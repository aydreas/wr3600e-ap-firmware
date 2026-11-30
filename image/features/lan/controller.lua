module("luci.controller.lansettings", package.seeall)

function index()
	entry({"admin", "network", "lansettings"}, cbi("network/lansettings"), _("LAN"), 61)
end
