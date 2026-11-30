-- The vendor SSID add/edit dialog without the controls this AP has no
-- backend for: the enterprise and OWE modes with their RADIUS fields, SSID
-- isolation (the vendor cvlan policy) and the rate limits (nft-qos). The
-- options stay defined for the vendor code but are neither shown nor saved,
-- so a stored value is left as it is.

local vendor = assert(loadfile(
	"/usr/lib/lua/luci/model/cbi/wireless/multi_ssid_add_edit_ssid_vendor.lua"))
setfenv(vendor, getfenv(1))
local maps = { vendor(...) }

local DROP = {
	nas_id = true, radius_server = true, radius_port = true,
	radius_secret = true, ssid_isolation = true,
	bandwidth_control = true, ddrate = true, uurate = true,
	bandwidth_control_sta = true, sta_ddrate = true, sta_uurate = true
}
local ENCRYPTION = {
	none = true, ["psk-mixed"] = true, psk2 = true, psk2psk3 = true, psk3 = true
}

for _, m in ipairs(maps) do
	for _, s in ipairs(m.children or {}) do
		local kept = {}
		for _, o in ipairs(s.children or {}) do
			if o.option == "encryption" and o.keylist then
				local keys, vals = {}, {}
				for i, k in ipairs(o.keylist) do
					if ENCRYPTION[k] then
						keys[#keys + 1] = k
						vals[#vals + 1] = o.vallist[i]
					end
				end
				o.keylist, o.vallist = keys, vals
			elseif o.option == "vlan" then
				-- U+2011 keeps the range on one line.
				o.description = "Puts this network on its own VLAN " ..
					"(10\226\128\1454094); leave empty for the main network."
			end
			if not DROP[o.option] then
				kept[#kept + 1] = o
			end
		end
		s.children = kept
	end
end

return unpack(maps)
