-- Status tile for the AP image. The vendor model asks a connectivity
-- service and the WAN interface that this image does not run; this panel
-- reports whether the AP's network is up (the default gateway answers, or
-- without a gateway the AP has an address), the board mode and the gateway.
-- The address is on the main LAN or on the management VLAN.

local dispatcher = require "luci.dispatcher"
local json = require "luci.json"
local fs = require "nixio.fs"

-- The gateway result is cached in RAM. A stale result is shown while a
-- detached probe refreshes it; only the first render after boot waits for
-- the probe, which is capped at one second.
local MAX_AGE = 30

local function store(state)
	return "echo $r > " .. state .. ".$$ && mv -f " .. state .. ".$$ " .. state
end

-- The gateway is part of the file name, so a changed gateway starts fresh.
local function gateway_probe(gw)
	local state = "/tmp/ap-gateway-" .. gw
	return state, "r=0; ping -c 1 -W 1 -w 1 -q " .. gw ..
		" >/dev/null 2>&1 && r=1; " .. store(state)
end

local function ubus_status(iface)
	local reply
	pcall(function()
		local f = io.popen("ubus -t 5 call network.interface." .. iface ..
			" status 2>/dev/null", "r")
		if f then
			local data = f:read("*a")
			f:close()
			if data and data ~= "" then
				reply = json.decode(data)
			end
		end
	end)
	if type(reply) == "table" then
		return reply
	end
	return nil
end

local function default_gateway(status)
	if type(status) ~= "table" or type(status.route) ~= "table" then
		return nil
	end
	for _, route in ipairs(status.route) do
		if type(route) == "table" and route.target == "0.0.0.0" and
		   tonumber(route.mask) == 0 and type(route.nexthop) == "string" then
			return route.nexthop
		end
	end
	return nil
end

local function build_url(path)
	local url
	pcall(function()
		url = dispatcher.build_url(path)
	end)
	return url or ("/cgi-bin/luci/" .. path)
end

local mode
pcall(function()
	local uci = require("luci.model.uci").cursor()
	mode = uci:get("system", "board", "workmode") or
		uci:get("system", "board", "type")
end)

local mode_name
if mode == "ap" then
	mode_name = translate("Wireless Access Point")
elseif mode == "router" then
	mode_name = translate("Wireless Router")
elseif mode and mode ~= "" then
	mode_name = tostring(mode)
else
	mode_name = translate("Unknown")
end

local function read_state(state)
	local value = fs.readfile(state)
	local mtime = fs.stat(state, "mtime")
	if not value or not mtime then
		return nil
	end
	value = value:match("^%s*([01])")
	if not value then
		return nil
	end
	return value == "1", os.time() - mtime
end

local function probe_state(state, probe)
	local online, age = read_state(state)
	if online == nil then
		os.execute(probe)
		online = read_state(state)
	elseif age < 0 or age > MAX_AGE then
		os.execute("(" .. probe .. ") </dev/null >/dev/null 2>&1 &")
	end
	return online
end

local function has_ipv4(status)
	return type(status) == "table" and
		type(status["ipv4-address"]) == "table" and
		status["ipv4-address"][1] ~= nil
end

local function valid_ip4(value)
	local a, b, c, d = tostring(value or ""):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
	return a and tonumber(a) <= 255 and tonumber(b) <= 255 and
		tonumber(c) <= 255 and tonumber(d) <= 255
end

-- The running management VLAN, from the alias' bridge (br-vlan<VID>).
local mgmt = ubus_status("mgmt")
local vlan
if type(mgmt) == "table" then
	local dev = mgmt.l3_device or mgmt.device
	vlan = type(dev) == "string" and dev:match("^br%-vlan(%d+)$")
end

local gw, addressed
if vlan then
	gw = default_gateway(mgmt)
	addressed = has_ipv4(mgmt)
else
	local dhcp, lan = ubus_status("lan_dhcp"), ubus_status("lan")
	gw = default_gateway(dhcp) or default_gateway(lan)
	addressed = has_ipv4(dhcp) or has_ipv4(lan)
end
if not valid_ip4(gw) then
	gw = nil
end
local gateway = gw or "-"

local online
if gw then
	online = probe_state(gateway_probe(gw))
else
	online = addressed
end

m = PanelPage("icon-router", translate("Status"))
m.footer = translate("More Details")
m.hyperlink = build_url("admin/network/lan")

s = m:section(Table, {
	{ content = translate("Operation Mode"), data = mode_name },
	{ content = translate("Gateway"), data = gateway },
})

local state
if online == true then
	s.class = "text-success"
	s.icon = "fa-check"
	state = translate("Connected")
elseif online == false then
	s.class = "text-danger"
	s.icon = "fa-times"
	state = translate("Not connected")
else
	s.class = "text-warning"
	s.icon = "fa-warning"
	state = translate("Unknown")
end
if vlan then
	state = state .. " (" .. translate("VLAN") .. " " .. vlan .. ")"
end

o = s:option(DummyValue, "content", translate("Network"))
o = s:option(DummyValue, "data", state)

return m
