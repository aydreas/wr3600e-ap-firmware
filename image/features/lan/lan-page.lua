-- LAN page for the AP image. Replaces the vendor StatusPage that reads the
-- wan/lan shape: one Status tab loads the local management state and the
-- blocked vendor Settings tab is not linked. The breadcrumb carries the
-- current address so a direct visit shows it before the tab is polled.

local state = require "luci.lanstate".state()

local description = translate("LAN")
if type(state.ipv4) == "string" and state.ipv4 ~= "" then
	description = description .. " - " .. state.ipv4
end

m = StatusPage("icon-lan", description)
m.tables = {
	{
		title = translate("Status"),
		xhr = "poll",
		url = "admin/network/lan/status",
		data = "detail=1",
	},
}

return m
