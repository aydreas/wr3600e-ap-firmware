-- SSH page: a service switch and a key list. The vendor admin/system/ssh
-- route stays blocked; the helper keeps the switch in the dropbear config. The key list parses last: once the whole form is valid
-- it runs the helper, so a bad key cannot change the service. Applying here
-- rather than in on_commit keeps a helper failure on the form; after a commit
-- the vendor shows its own applied dialog instead of the page.

local fs = require "nixio.fs"
local sys = require "luci.sys"
local cbi = require "luci.cbi"

local translate = translate or require("luci.i18n").translate

local Map = cbi.Map
local SimpleSection = cbi.SimpleSection
local Value = cbi.Value

local HELPER = "/usr/sbin/sshctl-ap"
-- Path prefix for the key file; the check runs a copy of this page
-- against a scratch tree.
local ROOT = ""
local KEYFILE = ROOT .. "/etc/dropbear/authorized_keys"

local new_enabled
local new_keys

local function trim(s)
	return (s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local state

-- The helper's status: the saved switch and whether port 22 listens.
local function status()
	if not state then
		state = {}
		local out = sys.exec(HELPER .. " status 2>/dev/null") or ""
		for k, v in out:gmatch("(%w+)=(%S*)") do
			state[k] = v
		end
	end
	return state
end

local function running()
	return status().dropbear == "running"
end

local function current_enabled()
	return status().enabled == "1" and "1" or "0"
end

-- LF line ends and one trailing newline; whitespace-only text becomes "".
local function normalize(text)
	text = (text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
	if not text:match("%S") then
		return ""
	end
	text = text:gsub("\n+$", "")
	return text .. "\n"
end

local function key_text()
	return fs.readfile(KEYFILE) or ""
end

local function check_keys(text)
	local n = 0
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		local probe = trim(line)
		if probe ~= "" and probe:sub(1, 1) ~= "#" then
			local kind, blob = line:match("^(%S+)%s+(%S+)")
			local core = blob and blob:match("^([A-Za-z0-9+/]+)=*$")
			if not kind or not core or #core < 8 or not (
			   kind:sub(1, 4) == "ssh-" or
			   kind:sub(1, 6) == "ecdsa-" or
			   kind:sub(1, 3) == "sk-") then
				return nil, translate("One of the keys is not a valid SSH public key.")
			end
			n = n + 1
		end
	end
	return n
end

local function helper(args)
	local rc = os.execute(HELPER .. " " .. args .. " >/dev/null 2>&1")
	state = nil
	return rc == 0 or rc == true
end

local function write_keys(text)
	local tmp = os.tmpname()
	if not tmp or not tmp:match("^/tmp/[%w_./-]+$") then
		return false
	end
	if not fs.writefile(tmp, text) then
		fs.unlink(tmp)
		return false
	end
	fs.chmod(tmp, 0600)
	local ok = helper("keys " .. tmp)
	fs.unlink(tmp)
	return ok
end

m = Map("sshkeys", translate("SSH"),
	translate("Sign in to this device over SSH with a key. Password sign-in is not accepted."))

s = m:section(SimpleSection)

local svc = s:option(Value, "enabled", translate("SSH"))
svc.template = "sshkeys/toggle"
svc.cfgvalue = function(self, section)
	return self.posted or current_enabled()
end
svc.status = function(self)
	if running() then
		return translate("Running on port 22")
	end
	return translate("Off")
end
-- SimpleSection renders its options as section 1 but parses them with only
-- the novld flag, which is set on the second pass after a commit.
svc.parse = function(self, novld)
	if novld then
		return
	end
	local section = 1
	local value = self:formvalue(section)
	if value ~= "0" and value ~= "1" then
		return
	end
	self.posted = value
	if value ~= current_enabled() then
		new_enabled = value
	end
end

s = m:section(SimpleSection, translate("Keys"))

local keys = s:option(Value, "keys", translate("Keys"))
keys.template = "sshkeys/keys"
keys.cfgvalue = function(self, section)
	return self.posted or key_text()
end
keys.parse = function(self, novld)
	if novld then
		return
	end
	local section = 1
	local value = self:formvalue(section)
	if value == nil then
		return
	end
	value = normalize(value)

	local n, err = check_keys(value)
	if n == 0 then
		local want = self.map:formvalue("cbid." .. self.config .. "." ..
			section .. ".enabled")
		if want ~= "0" and want ~= "1" then
			want = current_enabled()
		end
		if want == "1" then
			n, err = nil, translate("Keep at least one key while SSH is on.")
		end
	end
	if not n then
		self.posted = value
		self.errtext = err
		self.map.save = false
		return
	end
	if value ~= normalize(key_text()) then
		new_keys = value
	end
	if not self.map:formvalue("cbi.submit") or
	   not self.map:formvalue("cbi.apply") then
		return
	end

	if new_keys ~= nil and not write_keys(new_keys) then
		self.posted = value
		self.errtext = translate("The keys could not be saved.")
		self.map.save = false
		return
	end
	if new_enabled ~= nil and
	   not helper(new_enabled == "1" and "enable" or "disable") then
		svc.posted = nil
		self.errtext = translate("SSH could not be switched.")
		self.map.save = false
	end
end

return m
