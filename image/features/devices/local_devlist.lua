-- Local device list for the pure AP image: Wi-Fi stations come from the
-- vendor wireless ubus service, wired clients on the LAN ports from the bridge
-- forwarding tables (the uplink port excluded), addresses from the kernel ARP
-- table and the address learner (/usr/sbin/ap-devlearn), and names from
-- local device-name entries, then from the learner (the clients' own DHCP
-- requests). No cloud agent or DHCP server is involved.

local json = require "luci.json"

local M = {}

-- The learner's table: "MAC IP BRIDGE SEEN [NAME]", SEEN in seconds of
-- uptime, IP "-" while only the name is known.
M.LEARNED = "/tmp/ap-devlearn.table"
M.LEARNED_AGE = 86400
M.UPTIME = "/proc/uptime"
M.ARP = "/proc/net/arp"
M.MCORE_HOSTS = "/proc/net/mcore/hostname"
M.LEASES = "/tmp/dhcp.leases"

local function read_file(path)
	local f = io.open(path, "r")
	if not f then
		return nil
	end
	local data = f:read("*a")
	f:close()
	return data
end

local function run(cmd)
	local f = io.popen(cmd .. " 2>/dev/null", "r")
	if not f then
		return ""
	end
	local out = f:read("*a")
	f:close()
	return out or ""
end

local function trim(s)
	return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function upper(s)
	return (s or ""):upper()
end

-- 'uci show' output: config.sec.option='value' and config.sec='type'.
local function uci_sections(config)
	local sections = {}
	for line in run("uci -q show " .. config):gmatch("[^\n]+") do
		local sec, opt, val = line:match("^[%w_%-]+%.([^.=]+)%.([%w_%-]+)='(.*)'$")
		local name, typ = line:match("^[%w_%-]+%.([^.=]+)=([%w_%-]+)$")
		if sec then
			sections[sec] = sections[sec] or {}
			sections[sec][opt] = val
		elseif name then
			sections[name] = sections[name] or {}
			sections[name].type = typ
		end
	end
	return sections
end

local MAC = "%x%x:%x%x:%x%x:%x%x:%x%x:%x%x"

-- Calls fn(mac, ip, name) for each learned entry seen within LEARNED_AGE;
-- ip is nil while unknown, name nil unless it is a plain host name.
local function learned(fn)
	local now = tonumber((read_file(M.UPTIME) or ""):match("^(%d+)"))
	if not now then
		return
	end
	for line in (read_file(M.LEARNED) or ""):gmatch("[^\n]+") do
		local mac, ip, seen, name = line:match("^(" .. MAC .. ") (%S+) %S+ (%d+) (%S+)$")
		if not mac then
			mac, ip, seen = line:match("^(" .. MAC .. ") (%S+) %S+ (%d+)$")
		end
		seen = tonumber(seen)
		if mac and seen <= now and now - seen <= M.LEARNED_AGE then
			if name and (#name > 63 or not name:match("^%w[%w%._%-]*$")) then
				name = nil
			end
			fn(upper(mac), ip:match("^%d+%.%d+%.%d+%.%d+$"), name)
		end
	end
end

-- Device names: those set on the device pages first, then the names the
-- clients sent in their DHCP requests, then mcore's hostname table and any
-- DHCP lease file. Reverse DNS is not available on this AP.
function M.names()
	local names = {}
	for _, sec in pairs(uci_sections("luci")) do
		if sec.type == "devname" and sec.macaddr and sec.hostname and sec.hostname ~= "" then
			names[upper(sec.macaddr)] = sec.hostname
		end
	end
	learned(function(mac, _, name)
		if name and not names[mac] then
			names[mac] = name
		end
	end)
	local hostfile = read_file(M.MCORE_HOSTS)
	if hostfile then
		for line in hostfile:gmatch("[^\n]+") do
			local mac, name = line:match("^(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)%s+(.+)$")
			if mac and not names[upper(mac)] then
				names[upper(mac)] = trim(name)
			end
		end
	end
	local leases = read_file(M.LEASES)
	if leases then
		for line in leases:gmatch("[^\n]+") do
			local mac, name = line:match("^%S+%s+(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)%s+%S+%s+(%S+)")
			if mac and name ~= "*" and not names[upper(mac)] then
				names[upper(mac)] = name
			end
		end
	end
	return names
end

-- IPv4 address per MAC: the kernel ARP table (the hosts the AP talks to),
-- then what the learner saw in ARP and DHCP traffic within LEARNED_AGE.
function M.addresses()
	local addresses = {}
	for line in (read_file(M.ARP) or ""):gmatch("[^\n]+") do
		local ip, flags, mac = line:match("^(%d+%.%d+%.%d+%.%d+)%s+0x%x+%s+0x(%x+)%s+(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)")
		if ip and flags ~= "0" and mac ~= "00:00:00:00:00:00" then
			addresses[upper(mac)] = addresses[upper(mac)] or ip
		end
	end
	learned(function(mac, ip)
		if ip then
			addresses[mac] = addresses[mac] or ip
		end
	end)
	return addresses
end

-- The vendor wireless service reports rssi as 100 + dBm.
local function signal_dbm(rssi)
	if not rssi or rssi < 0 or rssi > 99 then
		return nil
	end
	return rssi - 100
end

-- Section names: wlanXY with X the radio (0 = 2.4G, 1 = 5G, 2 = 6G);
-- Y = 2 is the guest network and Y = 3 the mesh backhaul.
local BANDS = { ["0"] = "2.4G", ["1"] = "5G", ["2"] = "6G" }

function M.band(section)
	return BANDS[(section or ""):match("^wlan(%d)%d$") or ""]
end

function M.guest(section)
	return (section or ""):match("^wlan%d2$") ~= nil
end

local function mesh(section)
	return section:match("^wlan%d3$") ~= nil or section:match("^mld") ~= nil
end

function M.wifi(names, addresses)
	names = names or M.names()
	addresses = addresses or M.addresses()
	local list = {}
	for name, sec in pairs(uci_sections("wireless")) do
		if sec.type == "wifi-iface" and sec.mode == "ap" and sec.disabled ~= "1" and sec.ifname
		   and not mesh(name) then
			local ifname = sec.ifname
			local reply
			pcall(function()
				reply = json.decode(run("ubus -t 5 -S call wireless stalist '{\"iface\":\"" .. ifname .. "\"}'"))
			end)
			local stations = reply and reply[ifname] and reply[ifname].stalist or {}
			for _, st in ipairs(stations) do
				local mac = upper(st.macaddr)
				local station_name = st.hostname
				if type(station_name) ~= "string" or station_name == "" then
					station_name = nil
				end
				if mac ~= "" then
					list[#list + 1] = {
						kind = "wifi",
						mac = mac,
						iface = ifname,
						section = name,
						band = M.band(name),
						guest = M.guest(name),
						ssid = (sec.ssid ~= "" and sec.ssid) or sec.def_ssid,
						mode = st.mode,
						bw = st.bw,
						rssi = tonumber(st.rssi),
						signal = signal_dbm(tonumber(st.rssi)),
						txrate = tonumber(st.txrate),
						rxrate = tonumber(st.rxrate),
						txpackets = tonumber(st.txpackets),
						rxpackets = tonumber(st.rxpackets),
						txretries = tonumber(st.txretries),
						online = tonumber(st.assoctime),
						ip = addresses[mac],
						hostname = names[mac] or station_name,
					}
				end
			end
		end
	end
	table.sort(list, function(a, b)
		if a.iface ~= b.iface then
			return a.iface < b.iface
		end
		return a.mac < b.mac
	end)
	return list
end

-- Bridge port number to interface name, from sysfs.
local function bridge_ports(bridge)
	local ports = {}
	local dir = "/sys/class/net/" .. bridge .. "/brif"
	for name in run("ls " .. dir):gmatch("[^\n]+") do
		local no = trim(read_file(dir .. "/" .. name .. "/port_no") or "")
		no = no:match("^0x(%x+)$") or no
		local port = tonumber(no, 16)
		if port then
			ports[port] = name
		end
	end
	return ports
end

-- Physical port labels. eth3 is the WAN port, the AP's uplink port.
local PORT_LABELS = { eth2 = "LAN1", eth1 = "LAN2", eth0 = "LAN3", eth3 = "WAN" }
local LAN_PORTS = { eth0 = true, eth1 = true, eth2 = true }
local GATEWAY_CACHE = "/var/run/local-devlist.gw"

local function base_port(ifname)
	return (ifname or ""):match("^(eth%d+)")
end

function M.port_label(ifname)
	return PORT_LABELS[base_port(ifname) or ""]
end

-- Learned (not local) forwarding entries of every bridge, VLAN bridges
-- included: a LAN port with another untagged VLAN sits in br-vlan<VID>.
local function fdb_entries()
	local entries = {}
	for bridge in run("ls -d /sys/class/net/*/bridge"):gmatch("/sys/class/net/([%w%._%-]+)/bridge") do
		local ports = bridge_ports(bridge)
		for line in run("brctl showmacs " .. bridge):gmatch("[^\n]+") do
			local port, mac, localflag = line:match("^%s*(%d+)%s+(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)%s+(%a+)")
			local ifname = port and ports[tonumber(port)]
			if ifname and localflag == "no" then
				entries[#entries + 1] = { mac = upper(mac), ifname = ifname, base = base_port(ifname) }
			end
		end
	end
	return entries
end

local function find_entry(entries, mac)
	for _, e in ipairs(entries) do
		if e.mac == mac then
			return e
		end
	end
end

-- IPv4 default gateway and its interface from the kernel routing table.
local function default_gateway()
	for line in (read_file("/proc/net/route") or ""):gmatch("[^\n]+") do
		local dev, dest, gw, flags = line:match("^([%w%._%-]+)%s+(%x+)%s+(%x+)%s+(%x+)")
		flags = tonumber(flags or "0", 16) or 0
		if dest == "00000000" and gw ~= "00000000" and math.floor(flags / 2) % 2 == 1 and #gw == 8 then
			local ip = string.format("%d.%d.%d.%d", tonumber(gw:sub(7, 8), 16), tonumber(gw:sub(5, 6), 16),
				tonumber(gw:sub(3, 4), 16), tonumber(gw:sub(1, 2), 16))
			return ip, dev
		end
	end
end

local function read_cache()
	local ip, mac, t = (read_file(GATEWAY_CACHE) or ""):match("^(%S+) (%S+) (%d+)")
	return ip, mac, tonumber(t)
end

local function write_cache(ip, mac)
	local f = io.open(GATEWAY_CACHE, "w")
	if f then
		f:write(string.format("%s %s %d\n", ip, mac, os.time()))
		f:close()
	end
end

-- Base ports that lead upstream: the WAN port, plus the port on which the
-- default gateway is learned (the uplink may be plugged into a LAN port).
-- The gateway MAC comes from ARP, a cached probe or one ARP probe; without
-- it, IPv6 routers mark the uplink.
function M.uplinks(entries, addresses)
	entries = entries or fdb_entries()
	addresses = addresses or M.addresses()
	local uplinks = { eth3 = true }
	local found
	local ip, dev = default_gateway()
	if ip then
		local mac
		for m, a in pairs(addresses) do
			if a == ip then
				mac = m
			end
		end
		local cip, cmac, ct = read_cache()
		if not mac and cip == ip and cmac ~= "-" then
			mac = cmac
		end
		found = mac and find_entry(entries, mac)
		if not found and not (cip == ip and cmac == "-" and ct and os.time() - ct < 60) then
			local reply = run("arping -f -c 1 -w 1 -I " .. dev .. " " .. ip)
				:match("%[(%x%x:%x%x:%x%x:%x%x:%x%x:%x%x)%]")
			if reply then
				mac = upper(reply)
				if cmac ~= mac then
					write_cache(ip, mac)
				end
				entries = fdb_entries()
				found = find_entry(entries, mac)
			else
				write_cache(ip, "-")
			end
		end
	end
	if found then
		if found.base then
			uplinks[found.base] = true
		end
	else
		for line in run("ip -6 neigh show"):gmatch("[^\n]+") do
			local mac = line:match("lladdr (%x%x:%x%x:%x%x:%x%x:%x%x:%x%x).* router")
			local e = mac and find_entry(entries, upper(mac))
			if e and e.base then
				uplinks[e.base] = true
			end
		end
	end
	return uplinks, entries
end

-- Wired clients: MACs learned on the LAN ports, except the uplink port.
-- With all_ports, every MAC learned on an Ethernet port (the hosts behind
-- the uplink included).
function M.wired(names, addresses, all_ports)
	names = names or M.names()
	addresses = addresses or M.addresses()
	local uplinks, entries = {}, nil
	if all_ports then
		entries = fdb_entries()
	else
		uplinks, entries = M.uplinks(nil, addresses)
	end
	local list = {}
	local seen = {}
	for _, e in ipairs(entries) do
		local wanted = e.base and (all_ports or (LAN_PORTS[e.base] and not uplinks[e.base]))
		if wanted and not seen[e.mac] then
			seen[e.mac] = true
			list[#list + 1] = {
				kind = "wired",
				mac = e.mac,
				iface = e.ifname,
				port = PORT_LABELS[e.base],
				ip = addresses[e.mac],
				hostname = names[e.mac],
			}
		end
	end
	table.sort(list, function(a, b)
		if a.port ~= b.port then
			return (a.port or "") < (b.port or "")
		end
		return a.mac < b.mac
	end)
	return list
end

-- Connection name as the vendor pages spell it, untranslated.
function M.connection(device)
	if device.kind == "wired" then
		return "Wired"
	end
	local band = device.band or "2.4G"
	if device.guest then
		return "Guest " .. band .. " WiFi"
	end
	return band .. " WiFi"
end

-- Wi-Fi stations and wired clients, one entry per MAC; all_ports as in
-- M.wired().
function M.devices(all_ports)
	local names, addresses = M.names(), M.addresses()
	local list = M.wifi(names, addresses)
	local seen = {}
	for _, device in ipairs(list) do
		seen[device.mac] = true
	end
	for _, device in ipairs(M.wired(names, addresses, all_ports)) do
		if not seen[device.mac] then
			seen[device.mac] = true
			list[#list + 1] = device
		end
	end
	return list
end

return M
