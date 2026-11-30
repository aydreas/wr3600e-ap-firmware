-- Device details of the Devices page: address and connection from the local
-- device list, and the device name, kept as a local device-name entry.

local dl = require "local_devlist"

local mac = (luci.http.formvalue("macaddr") or ""):upper()
if not mac:match("^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$") then
	mac = nil
end

local device = {}
if mac then
	pcall(function()
		for _, d in ipairs(dl.devices()) do
			if d.mac == mac then
				device = d
				break
			end
		end
	end)
end

m = Map("luci", translate("Device Information"))
m.embedded = luci.http.formvalue("embedded")

s = m:section(TypedSection, "_dummy", "")
s.cfgsections = function()
	return { "_devname" }
end

o = s:option(DummyValue, "_macaddr", translate("MAC-Address"))
o.value = mac or "---"

o = s:option(DummyValue, "_ipaddr", translate("IP Address"))
o.value = device.ip or "---"

if device.kind then
	local via = translate(dl.connection(device))
	if device.port then
		via = via .. " (" .. device.port .. ")"
	end
	o = s:option(DummyValue, "_connection", translate("Connection"))
	o.value = via
end

if device.ssid then
	o = s:option(DummyValue, "_ssid", translate("SSID"))
	o.value = device.ssid
end

if device.online then
	o = s:option(DummyValue, "_timestamp", translate("Online Time"))
	o.value = os.date("%Y-%m-%d %H:%M:%S", os.time() - device.online)
end

if not mac then
	return m
end

local function each_entry(fn)
	m.uci:foreach("luci", "devname", function(sec)
		if (sec.macaddr or ""):upper() == mac then
			fn(sec)
		end
	end)
end

name = s:option(Value, "hostname", translate("Device Name"))
name.datatype = "strmaxlength(64)"
name.validator = "strmaxlength=\"64\""
name.rmempty = true
-- An empty field shows the name the list uses (the client's DHCP name).
name.placeholder = device.hostname

function name.cfgvalue(self, section)
	local value
	each_entry(function(sec)
		value = value or sec.hostname
	end)
	return value
end

function name.write(self, section, value)
	local found = false
	each_entry(function(sec)
		found = true
		m.uci:set("luci", sec[".name"], "hostname", value)
	end)
	if not found then
		m.uci:section("luci", "devname", nil, { macaddr = mac, hostname = value })
	end
	m.uci:save("luci")
end

function name.remove(self, section)
	local names = {}
	each_entry(function(sec)
		names[#names + 1] = sec[".name"]
	end)
	for _, n in ipairs(names) do
		m.uci:delete("luci", n)
	end
	m.uci:save("luci")
end

return m
