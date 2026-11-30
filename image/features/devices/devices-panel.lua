-- Devices tile on the dashboard and the Status tab of the Devices page
-- (detail=1). Counts the local device list: the tile counts the Wi-Fi
-- stations of this AP; the Status tab adds the wired clients on its LAN
-- ports.

local http = require "luci.http"
local dispatcher = require "luci.dispatcher"

local function build_url(path)
	local url
	pcall(function()
		url = dispatcher.build_url(path)
	end)
	return url or ("/cgi-bin/luci/" .. path)
end

local bands = { "2.4G", "5G", "6G" }
local main, guest = {}, {}
for _, b in ipairs(bands) do
	main[b], guest[b] = 0, 0
end
local wired = 0

pcall(function()
	local dl = require "local_devlist"
	for _, device in ipairs(dl.devices()) do
		if device.kind == "wired" then
			wired = wired + 1
		elseif main[device.band] then
			local t = device.guest and guest or main
			t[device.band] = t[device.band] + 1
		end
	end
end)

local wifi = 0
for _, b in ipairs(bands) do
	wifi = wifi + main[b] + guest[b]
end
local total = wifi + wired

local rows = {}
local function row(label, count)
	rows[#rows + 1] = { content = label, data = tostring(count) }
end

if http.formvalue("detail") then
	m = SimplePage()
	m.embedded = true
	m.nomodal = true

	row(translate("2.4G WiFi"), main["2.4G"])
	row(translate("5G WiFi"), main["5G"])
	if main["6G"] > 0 then
		row(translate("6G WiFi"), main["6G"])
	end
	if guest["2.4G"] > 0 then
		row(translate("2.4G Guest Network"), guest["2.4G"])
	end
	if guest["5G"] > 0 then
		row(translate("5G Guest Network"), guest["5G"])
	end
	if guest["6G"] > 0 then
		row(translate("6G Guest Network"), guest["6G"])
	end
	row(translate("Wired"), wired)
else
	m = PanelPage("icon-device", translate("Devices"))
	m.footer = translate("More Details")
	m.hyperlink = build_url("admin/network/devices")

	row(translate("2.4G WiFi"), main["2.4G"] + guest["2.4G"])
	row(translate("5G WiFi"), main["5G"] + guest["5G"])
	if main["6G"] + guest["6G"] > 0 then
		row(translate("6G WiFi"), main["6G"] + guest["6G"])
	end
	total = wifi
end

s = m:section(Table, rows)
s.class = "text-success"
if http.formvalue("detail") then
	s.rowcolors = true
else
	s.icon = "fa-check"
end

o = s:option(DummyValue, "content", translate("Devices"))
o = s:option(DummyValue, "data", tostring(total))

return m
