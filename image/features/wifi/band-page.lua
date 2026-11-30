-- The vendor band page (SSID table and Advanced Settings of one band).
-- While the band's SSID is not up (a restart, the DFS wait, a Wi-Fi Schedule
-- off time, no SSID enabled) the vendor offers only Auto for the channel,
-- and on 5 GHz also for the width; the table's Delete and Add buttons submit
-- the same form, so any submit would store Auto on the radio. Such a list
-- also gets the radio's saved value, which the page then shows and a submit
-- leaves unchanged.

local vendor = assert(loadfile(
	"/usr/lib/lua/luci/model/cbi/wireless/multi_ssid_config_vendor.lua"))
setfenv(vendor, getfenv(1))
local maps = { vendor(...) }

local AUTO = { htbw = "auto", channel = "0" }

local function only_auto(o)
	return o.keylist and #o.keylist == 1 and o.keylist[1] == AUTO[o.option]
end

for _, m in ipairs(maps) do
	for _, s in ipairs(m.children or {}) do
		for _, o in ipairs(s.children or {}) do
			if AUTO[o.option] and s.section and only_auto(o) then
				local saved = o:cfgvalue(s.section)
				saved = saved and tostring(saved)
				if saved and saved ~= "" and saved ~= AUTO[o.option] then
					local mhz = saved:match("^ht(%d+)$")
					o:value(saved, mhz and translatef("%d MHz", tonumber(mhz)) or saved)
				end
				-- The vendor shows this channel list only with Auto width.
				if o.option == "channel" then
					o.deps = {}
				end
			end
		end
	end
end

return unpack(maps)
