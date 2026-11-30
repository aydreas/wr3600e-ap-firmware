-- Device list of the Devices page: the Wi-Fi stations of this AP and the
-- wired clients on its LAN ports, from the local device list. Same layout as
-- the vendor list; the link rate replaces the real-time traffic rate, and the
-- connection names the port or the SSID.

local dispatcher = require "luci.dispatcher"
local util = require "luci.util"

local dl = require "local_devlist"

local devices = {}
pcall(function()
	devices = dl.devices()
end)

local BAND_ORDER = { ["2.4G"] = 1, ["5G"] = 2, ["6G"] = 3 }

local function rank(d)
	if d.kind == "wired" then
		return 10
	end
	return (BAND_ORDER[d.band] or 4) + (d.guest and 4 or 0)
end

table.sort(devices, function(a, b)
	local ra, rb = rank(a), rank(b)
	if ra ~= rb then
		return ra < rb
	end
	if (a.port or "") ~= (b.port or "") then
		return (a.port or "") < (b.port or "")
	end
	return (a.mac or "") < (b.mac or "")
end)

local function connection(d)
	local text = translate(dl.connection(d))
	local where = d.port or d.ssid
	if where and where ~= "" then
		text = text .. " (" .. where .. ")"
	end
	return text
end

local function icon(d)
	if d.kind == "wired" then
		return "icon-ethernet"
	elseif d.mode == "11be" then
		return "icon-wifi7"
	elseif d.mode == "11ax" then
		return "icon-wifi6"
	elseif d.mode == "11ac" then
		return "icon-wifi5"
	end
	return "icon-wifi"
end

local function short(name)
	if #name >= 20 then
		return name:sub(1, 16) .. "..."
	end
	return name
end

-- Station rates as seen by the AP: it receives what the device sends.
local function link_rate(d)
	if d.kind == "wired" or not (d.txrate or d.rxrate) then
		return "---"
	end
	local function mbps(v)
		return v and string.format("%d %s", v, translate("Mbps")) or "---"
	end
	return "<i class=\"fa fa-long-arrow-up\" aria-hidden=\"true\"></i> " .. mbps(d.rxrate) ..
		"<br /><i class=\"fa fa-long-arrow-down\" aria-hidden=\"true\"></i> " .. mbps(d.txrate)
end

local rows = {}
for _, d in ipairs(devices) do
	local name = util.pcdata(short(d.hostname or translate("Unknown")))
	local via = util.pcdata(connection(d))
	rows[#rows + 1] = {
		idx = tostring(#rows + 1),
		icon = icon(d),
		hostname = name .. "<br /><span class=\"text-primary\">" .. via .. "</span>",
		hostnamexs = name .. "<br />" .. (d.ip or d.mac) .. "<br /><span class=\"text-primary\">" .. via .. "</span>",
		ipmac = (d.ip or "---") .. "<br />" .. d.mac,
		speed = link_rate(d),
		signal = d.signal and (d.signal .. " " .. translate("dBm")) or "---",
		online = d.online and util.formatTime(d.online, translate("Day")) or "---",
		devinfo = "macaddr=" .. d.mac,
	}
end

m = SimplePage()
m.embedded = true
m.nomodal = true

s = m:section(Table, rows)

p = s:option(DummyValue, "idx", translate("No."))
p.class = "hidden-xs"

p = s:option(DummyValue, "hostname", translate("Hostname"))
p.class = "hidden-xs"

p = s:option(DummyValue, "hostnamexs", translate("Hostname"))
p.class = "visible-xs"

p = s:option(Icon, "icon")
p.class = "hidden-xs"

p = s:option(DummyValue, "ipmac", translate("IP / MAC Address"))
p.class = "hidden-xs"

p = s:option(DummyValue, "speed", translate("Link Rate"))
p.class = "hidden-xs"

p = s:option(DummyValue, "signal", translate("Signal"))
p.class = "hidden-xs"

p = s:option(DummyValue, "online", translate("Duration"))
p.class = "hidden-xs"

d = s:option(Button, "devinfo", translate("Operation"))
d.hyperlink = dispatcher.build_url("admin/network/devices/devinfo")
d.iconstyle = "edit fa-lg"
d.inputstyle = "btn-link"
d.inputtitle = ""
d.nonbsp = true

return m
