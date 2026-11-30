-- Port VLAN editor. Saving runs /usr/sbin/ap-netgen apply: the bridge
-- membership changes on the running unit and stays. The network and Wi-Fi
-- are not restarted.
-- Each LAN port has one untagged VLAN (pvid) and an optional tagged list; the
-- mode is derived from the tagged list (empty = access, else trunk). The WAN
-- uplink always carries every VLAN, so only its PVID is editable.

local m, s, o

-- ifname -> front-panel label (board DB R82/3lans1wan).
local LABELS = { eth2 = "LAN1", eth1 = "LAN2", eth0 = "LAN3", eth3 = "WAN" }
local ORDER = { eth2 = 1, eth1 = 2, eth0 = 3, eth3 = 4 }
local UPLINK = "eth3"

local function trim(value)
	return ((value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function as_list(value)
	if type(value) == "table" then
		return value
	end
	local list = {}
	for token in tostring(value or ""):gmatch("[^,%s]+") do
		list[#list + 1] = token
	end
	return list
end

-- Returns the number for "1" or "10".."4094", else nil.
local function vlan_number(token, allow_main)
	if not token:match("^%d+$") or #token > 4 then
		return nil
	end
	local n = tonumber(token)
	if allow_main and n == 1 then
		return n
	end
	if n >= 10 and n <= 4094 then
		return n
	end
	return nil
end

m = Map("lanports", translate("Port VLAN"),
	translate("Choose the VLANs for each port. PVID 1 is your main network. Tagged VLANs are only for VLAN-aware devices such as managed switches. The WAN port carries all VLANs; only its PVID is untagged. Changes apply right away. If you can no longer reach the access point, hold its reset button for 2 seconds to return to the defaults."))

local function ifname(section)
	return m:get(section, "ifname") or ""
end

local function is_uplink(section)
	return ifname(section) == UPLINK
end

local function port_error(section, message)
	return nil, (LABELS[ifname(section)] or "") .. ": " .. message
end

s = m:section(TypedSection, "port")
s.anonymous = true
s.addremove = false
s.template = "cbi/tblsection"

function s.filter(self, section)
	return LABELS[ifname(section)] ~= nil
end

function s.cfgsections(self)
	local list = TypedSection.cfgsections(self)
	table.sort(list, function(a, b)
		return (ORDER[ifname(a)] or 9) < (ORDER[ifname(b)] or 9)
	end)
	return list
end

o = s:option(DummyValue, "_label", translate("Port"))
o.width = 20
function o.cfgvalue(self, section)
	return LABELS[ifname(section)] or ""
end

o = s:option(Value, "pvid", translate("PVID"))
o.width = 30
o.placeholder = "1"
o.rmempty = true
o.fullscreen = true
o.description = translate("VLAN for untagged traffic on this port; 1 is the main network.")

function o.validate(self, value, section)
	value = trim(value)
	if value == "" then
		return "1"
	end
	local n = vlan_number(value, true)
	if not n then
		return port_error(section, translate("The PVID must be 1 or 10-4094."))
	end
	return tostring(n)
end

-- The uplink's tagged list may not repeat its PVID.
local function drop_uplink_tag(self, section, pvid)
	if not is_uplink(section) then
		return
	end
	local keep = {}
	for _, vid in ipairs(as_list(self.map:get(section, "tagged"))) do
		if tonumber(vid) ~= tonumber(pvid) then
			keep[#keep + 1] = vid
		end
	end
	if #keep > 0 then
		self.map:set(section, "tagged", keep)
	else
		self.map:del(section, "tagged")
	end
end

function o.write(self, section, value)
	drop_uplink_tag(self, section, value)
	return self.map:set(section, "pvid", value)
end

-- An empty field means the main network.
function o.remove(self, section)
	return self:write(section, "1")
end

o = s:option(Value, "tagged", translate("Tagged VLANs"))
o.width = 50
o.placeholder = translate("None")
o.rmempty = true
o.fullscreen = true
o.description = translate("Optional. Extra VLANs sent tagged on this port, for a VLAN-aware switch or access point. Separate them with commas.")

function o.cfgvalue(self, section)
	if is_uplink(section) then
		return translate("All VLANs")
	end
	if self.map:get(section, "mode") ~= "trunk" then
		return nil
	end
	local list = as_list(self.map:get(section, "tagged"))
	if #list == 0 then
		return nil
	end
	return table.concat(list, ", ")
end

function o.render(self, section, scope)
	if is_uplink(section) then
		local template = self.template
		self.template = "cbi/dvalue"
		Value.render(self, section, scope)
		self.template = template
	else
		Value.render(self, section, scope)
	end
end

function o.parse(self, section, novld)
	if not is_uplink(section) then
		Value.parse(self, section, novld)
	end
end

function o.validate(self, value, section)
	local untagged = trim(self.map:formvalue(
		"cbid.lanports." .. section .. ".pvid"))
	untagged = tonumber(untagged ~= "" and untagged or "1")

	local seen, list = {}, {}
	for _, token in ipairs(as_list(value)) do
		local n = vlan_number(token, false)
		if not n then
			return port_error(section, translate("Tagged VLANs must be 10-4094, separated by commas."))
		end
		if n == untagged then
			return port_error(section, translate("A tagged VLAN cannot be the same as the PVID."))
		end
		if not seen[n] then
			seen[n] = true
			list[#list + 1] = tostring(n)
		end
	end
	return table.concat(list, " ")
end

function o.write(self, section, value)
	local list = as_list(value)
	if #list == 0 then
		return self:remove(section)
	end
	self.map:set(section, "mode", "trunk")
	return self.map:set(section, "tagged", list)
end

function o.remove(self, section)
	self.map:set(section, "mode", "access")
	return self.map:del(section, "tagged")
end

m.on_commit = function(self)
	if os.execute("/usr/sbin/ap-netgen apply >/dev/null 2>&1") ~= 0 then
		self.warnmessage = translate("These port settings could not be used. Check the VLAN numbers and save again.")
	end
end

return m
