-- Diagnosis "Devices" step: warns about low-rate Wi-Fi stations, read from
-- the local device list.

local dl = require "local_devlist"

local devices = dl.wifi()

local lowrate = false
for _, device in ipairs(devices) do
	if device.mode == "11a" or device.mode == "11b" or device.mode == "11g" then
		lowrate = true
	end
end

m = SimpleForm("device")
m.embedded = true
m.nomodal = true
m.submit = false

s = m:section(SimpleSection)

if lowrate then
	p = s:option(DummyValue, "apcount", "text-warning",
		translate("There are low-rate devices (802.11a/b/g) in the network, which may affect the overall network efficiency."))
	p.template = "diag/dvalue"
end

return m
