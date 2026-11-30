module("luci.controller.lanports", package.seeall)

function index()
	entry({"admin", "network", "lanports"}, cbi("network/lanports"), _("Port VLAN"), 60)
end
