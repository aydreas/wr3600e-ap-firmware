-- LAN address editor. Saving runs /usr/sbin/ap-netgen apply: the network
-- config is rewritten and applied to the running unit, and it stays. The
-- network and Wi-Fi are not restarted. Port membership belongs to the Port
-- VLAN page.

local m, s, o

local state = require "luci.lanstate".state()

local function trim(value)
	return ((value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function or_text(value, fallback)
	if type(value) == "string" and value ~= "" then
		return value
	end
	return fallback
end

m = Map("lansettings", translate("LAN"),
	translate("How this access point gets its IP address on your network. Changes apply right away. If the address changes, open the access point at its new address; your router's list of DHCP clients shows it. If you can no longer reach the access point, hold its reset button for 2 seconds to return to the defaults."))

local function formvalue(name)
	return m:formvalue(name)
end

-- Current status ------------------------------------------------------------

s = m:section(NamedSection, "settings", "lansettings", translate("Current Status"))
s.addremove = false

local function status_row(name, title, value)
	local row = s:option(DummyValue, name, title)
	row.cfgvalue = function()
		return value
	end
end

local live_mode = state.live_mode or state.mode
status_row("_now_net", translate("Network"),
	state.live_vlan and
	(translate("Management VLAN") .. " " .. state.live_vlan) or
	translate("Main network"))
status_row("_now_mode", translate("Mode"),
	live_mode == "static" and translate("Static") or
	translate("Automatic (DHCP)"))
status_row("_now_ip", translate("IP Address"),
	or_text(state.ipv4, translate("Not connected")))
status_row("_now_mask", translate("Subnet Mask"),
	or_text(state.netmask, translate("Unknown")))
status_row("_now_gw", translate("Default Gateway"),
	or_text(state.gateway, translate("None")))

-- Address settings ------------------------------------------------------------

s = m:section(NamedSection, "settings", "lansettings", translate("Settings"))
s.addremove = false

o = s:option(ListValue, "mode", translate("IP Address"))
o:value("dhcp", translate("Automatic (DHCP)"))
o:value("static", translate("Static"))
o.default = "dhcp"
o.rmempty = false
o.validate = function(self, value, section)
	if value == "static" and trim(formvalue(
		"cbid.lansettings." .. section .. ".ipaddr")) == "" then
		return nil, translate("Enter an IP address.")
	end
	return value
end

-- In automatic mode the static fields start from the current address, so
-- switching to static keeps the access point where it is. A submitted form
-- is compared with the saved values, so the prefill is off while parsing.
local prefill = state.mode ~= "static" and not formvalue("cbi.submit")

local function prefilled(option, live)
	option.cfgvalue = function(self, section)
		if prefill and type(live) == "string" and live ~= "" then
			return live
		end
		return Value.cfgvalue(self, section)
	end
end

o = s:option(Value, "ipaddr", translate("Static IP"))
prefilled(o, state.ipv4)
o.datatype = "ip4addr"
o.rmempty = false
o:depends("mode", "static")

o = s:option(Value, "netmask", translate("Subnet Mask"))
o.datatype = "ip4addr"
o.default = "255.255.255.0"
o.rmempty = false
o:depends("mode", "static")
prefilled(o, state.netmask)

o = s:option(Value, "gateway", translate("Default Gateway"))
o.datatype = "ip4addr"
o.rmempty = true
o:depends("mode", "static")
o.description = translate("Usually the address of your router.")
prefilled(o, state.gateway)

-- The two DNS fields share the space-separated "dns" option.
local function dns_list(section)
	local list = {}
	local value = m:get(section, "dns")
	if prefill and state.dns then
		value = state.dns
	end
	if type(value) == "table" then
		value = table.concat(value, " ")
	end
	for ip in tostring(value or ""):gmatch("[^,%s]+") do
		list[#list + 1] = ip
	end
	return list
end

local function store_dns(self, section)
	local list = {}
	for _, name in ipairs({ "dns1", "dns2" }) do
		local value = trim(formvalue("cbid.lansettings." .. section .. "." .. name))
		if value ~= "" then
			list[#list + 1] = value
		end
	end
	if #list > 0 then
		return self.map:set(section, "dns", table.concat(list, " "))
	end
	return self.map:del(section, "dns")
end

for index, name in ipairs({ "dns1", "dns2" }) do
	o = s:option(Value, name, index == 1 and translate("Preferred DNS") or
		translate("Alternate DNS"))
	o.datatype = "ip4addr"
	o.rmempty = true
	o:depends("mode", "static")
	o.cfgvalue = function(self, section)
		return dns_list(section)[index]
	end
	o.write = store_dns
	o.remove = store_dns
end

-- Management VLAN ------------------------------------------------------------

s = m:section(NamedSection, "settings", "lansettings", translate("Management VLAN"))
s.addremove = false
s.description = translate("Optional. The access point then has its only address on this VLAN, using the IP Address settings above, and cannot be reached from the main network.")

-- mgmt_enabled only drives the form; the generator uses mgmt_vlan.
o = s:option(Flag, "mgmt_enabled", translate("Management VLAN"))
o.default = "0"
o.rmempty = false
o.cfgvalue = function(self, section)
	local value = self.map:get(section, "mgmt_enabled")
	if value == "0" or value == "1" then
		return value
	end
	return (self.map:get(section, "mgmt_vlan") or "") ~= "" and "1" or "0"
end
o.write = function(self, section, value)
	if value ~= "1" then
		value = "0"
		self.map:del(section, "mgmt_vlan")
	end
	return self.map:set(section, "mgmt_enabled", value)
end
o.remove = function(self, section)
	return self:write(section, "0")
end
o.validate = function(self, value, section)
	if value == "1" and trim(formvalue(
		"cbid.lansettings." .. section .. ".mgmt_vlan")) == "" then
		return nil, translate("Enter the VLAN ID.")
	end
	return value
end

o = s:option(Value, "mgmt_vlan", translate("VLAN ID"))
o.rmempty = false
o.placeholder = "10-4094"
o:depends("mgmt_enabled", "1")
o.validate = function(self, value)
	value = trim(value)
	local vid = value:match("^%d+$") and tonumber(value)
	if not vid or vid < 10 or vid > 4094 then
		return nil, translate("The VLAN ID must be 10-4094.")
	end
	return tostring(vid)
end

o = s:option(DummyValue, "_mgmt_warning", " ")
o.class = "text-warning"
o:depends("mgmt_enabled", "1")
o.cfgvalue = function()
	return translate("This page will only open from this VLAN. Make sure your computer can reach it, or you will lose access.")
end

m.on_commit = function(self)
	if os.execute("/usr/sbin/ap-netgen apply >/dev/null 2>&1") ~= 0 then
		self.warnmessage = translate("These settings could not be used. Check the addresses and save again.")
	end
end

return m
