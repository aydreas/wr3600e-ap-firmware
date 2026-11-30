-- Local management state shared by the plaintext LAN page and status models.
-- Reads the running address: the network.mgmt alias when a management VLAN
-- is up, else the lan_dhcp lease or the static network.lan address, with the
-- default route and DNS servers; no vendor wan/lan placeholders are used.

local json = require "luci.json"

local M = {}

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

local function first_ipv4_parts(status)
	if type(status) ~= "table" or
		type(status["ipv4-address"]) ~= "table" then
		return nil
	end
	local addr = status["ipv4-address"][1]
	if type(addr) == "table" and type(addr.address) == "string" and
		addr.address ~= "" then
		return addr.address, addr.mask
	end
	return nil
end

local function mask_to_ipv4(mask)
	local bits = tonumber(mask)
	if not bits or bits < 0 or bits > 32 then
		return nil
	end
	local value = 0
	for i = 1, bits do
		value = value + 2 ^ (32 - i)
	end
	local octets = {}
	for i = 1, 4 do
		local shift = 2 ^ (8 * (4 - i))
		octets[i] = tostring(math.floor(value / shift) % 256)
	end
	return table.concat(octets, ".")
end

local function default_gateway(status)
	if type(status) ~= "table" or type(status.route) ~= "table" then
		return nil
	end
	for _, route in ipairs(status.route) do
		if type(route) == "table" and route.target == "0.0.0.0" and
			tonumber(route.mask) == 0 and
			type(route.nexthop) == "string" and route.nexthop ~= "" then
			return route.nexthop
		end
	end
	return nil
end

local function status_dns(status)
	local list = {}
	if type(status) == "table" and type(status["dns-server"]) == "table" then
		for _, server in ipairs(status["dns-server"]) do
			if type(server) == "string" and server ~= "" then
				list[#list + 1] = server
			end
		end
	end
	return list
end

local function join(list)
	if #list == 0 then
		return nil
	end
	return table.concat(list, ", ")
end

local function uci_dns(get)
	local value = get("network", "lan", "dns")
	if type(value) == "table" then
		value = table.concat(value, ", ")
	end
	if type(value) == "string" and value ~= "" then
		return value
	end
	return nil
end

local function uci_netmask(get)
	local value = get("network", "lan", "netmask")
	if type(value) == "string" and value ~= "" then
		return value
	end
	return nil
end

function M.state()
	local uci = require("luci.model.uci").cursor()

	local function get(config, section, option)
		local ok, value = pcall(function()
			return uci:get(config, section, option)
		end)
		if ok then
			return value
		end
		return nil
	end

	local dhcp = ubus_status("lan_dhcp")
	local lan = ubus_status("lan")
	local mgmt = ubus_status("mgmt")

	-- The running management VLAN, from the alias' bridge (br-vlan<VID>).
	local live_vlan
	if type(mgmt) == "table" then
		local dev = mgmt.l3_device or mgmt.device
		live_vlan = type(dev) == "string" and dev:match("^br%-vlan(%d+)$")
	end

	local ipv4, prefix, gateway, dns, live_mode
	if live_vlan then
		ipv4, prefix = first_ipv4_parts(mgmt)
		gateway = default_gateway(mgmt) or get("network", "mgmt", "gateway")
		dns = join(status_dns(mgmt))
		live_mode = mgmt.proto == "static" and "static" or "dhcp"
	else
		local dhcp_ip, dhcp_mask = first_ipv4_parts(dhcp)
		local lan_ip, lan_mask = first_ipv4_parts(lan)
		ipv4 = dhcp_ip or lan_ip
		prefix = dhcp_mask or lan_mask
		gateway = default_gateway(dhcp) or default_gateway(lan) or
			get("network", "lan", "gateway")
		dns = join(status_dns(dhcp)) or join(status_dns(lan)) or
			uci_dns(get)
		if dhcp_ip then
			live_mode = "dhcp"
		elseif lan_ip then
			live_mode = "static"
		end
	end

	local state = {
		mode = get("lansettings", "settings", "mode") or "dhcp",
		ipv4 = ipv4,
		prefix = prefix,
		netmask = mask_to_ipv4(prefix) or (not live_vlan and uci_netmask(get)) or nil,
		gateway = gateway,
		dns = dns,
		live_mode = live_mode,
		live_vlan = live_vlan or nil,
	}

	if state.mode ~= "static" then
		state.mode = "dhcp"
	end

	local vid = get("lansettings", "settings", "mgmt_vlan")
	if type(vid) == "string" and vid ~= "" then
		state.mgmt_vlan = (vid:gsub("^0+", ""))
	end

	return state
end

return M
