-- Local mcore shim. The vendor devlist() fails on this image (it indexes a
-- nil value), so it returns the local device list instead, with the hosts
-- behind the uplink port (Wake on LAN and Administration pick from it). The
-- vendor helpers and devlist6() stay as they are.

require "mcore_vendor"

local vendor = package.loaded["mcore"]
if type(vendor) ~= "table" then
	return {}
end

local function local_devices()
	local ok, dl = pcall(require, "local_devlist")
	if not ok or type(dl) ~= "table" then
		return {}
	end
	local ok2, devices = pcall(dl.devices, true)
	if not ok2 or type(devices) ~= "table" then
		return {}
	end
	return devices
end

function vendor.devlist(iface)
	local list = {}
	for _, d in ipairs(local_devices()) do
		if d.ip and d.mac then
			list[d.ip] = {
				ipaddr = d.ip,
				macaddr = d.mac,
				hostname = d.hostname,
				interface = d.iface,
				iface = d.kind == "wifi" and (d.section or d.iface) or "eth",
				online = tostring(d.online or 0),
				inactive = "0",
				upspeed = "0",
				upbytes = "0",
				downspeed = "0",
				downbytes = "0",
				inbytes = "0",
				outbytes = "0",
				uppkts = d.txpackets and tostring(d.txpackets) or "0",
				downpkts = d.rxpackets and tostring(d.rxpackets) or "0",
				rssi = d.rssi,
				mode = d.mode,
				bw = d.bw,
				txrate = d.txrate,
				rxrate = d.rxrate,
				txpackets = d.txpackets,
				rxpackets = d.rxpackets,
				txretries = d.txretries,
			}
		end
	end
	return list
end

return vendor
