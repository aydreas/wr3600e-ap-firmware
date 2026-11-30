-- The vendor Administration page without the Local Managers choice: only
-- the firewall enforces "Specified Devices", and the firewall is off on this
-- AP. The saved choice is left as it is.

local vendor = assert(loadfile(
	"/usr/lib/lua/luci/model/cbi/system/administration_vendor.lua"))
setfenv(vendor, getfenv(1))
local maps = { vendor(...) }

local DROP = { rule = true, cur_device = true, maclist = true }

for _, m in ipairs(maps) do
	for _, s in ipairs(m.children or {}) do
		if s.section == "localweb" then
			local kept = {}
			for _, o in ipairs(s.children or {}) do
				if DROP[o.option] then
					s.fields[o.option] = nil
				else
					kept[#kept + 1] = o
				end
			end
			s.children = kept
		end
	end
end

return unpack(maps)
