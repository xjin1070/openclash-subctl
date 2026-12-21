-- luci.controller.subctl
-- Portable LuCI controller for OpenClash SubCtl (multi-subscription merge, node pool, speedtest, streaming unlock, connections)

module("luci.controller.subctl", package.seeall)

local fs   = require "nixio.fs"
local sys  = require "luci.sys"
local http = require "luci.http"

local ACTION_LOG = "/tmp/dsh-last.log"
local NODES_LUA  = "/usr/share/openclash/subctl_nodes.lua"
local EXCL_FILE  = "/etc/openclash/merged.exclude"
local MERGE_SH   = "/usr/share/openclash/merge_subs.sh"

function index()
	if not fs.access("/usr/share/openclash/subctl_status.sh") then
		return
	end

	entry({"admin", "services", "openclash", "subctl"}, call("page_main"), _("订阅控制"), 95).leaf = true
	entry({"admin", "services", "openclash", "subctl_nodes"}, call("page_pool"), _("节点池"), 96).leaf = true
	entry({"admin", "services", "openclash", "subctl_conn"}, call("page_conn"), _("实时连接"), 97).leaf = true
	entry({"admin", "services", "openclash", "subctl_api"}, call("api")).leaf = true
end

local j    = require "luci.jsonc"
local nix  = require "nixio"
local core = dofile("/usr/share/openclash/dsh_core.lua")
local dir  = "/etc/openclash/config/"

local function reply(obj)
	http.prepare_content("application/json")
	http.write(j.stringify(obj))
end

local function fail(msg)
	return reply({ ok = false, error = msg, msg = msg })
end

local function locked(key, fn)
	local h = nix.open("/tmp/dsh-" .. key .. ".lock", "w", "600")
	if not h or not h:lock("tlock") then
		if h then h:close() end
		return { ok = false, error = "任务进行中，请稍后重试" }
	end
	local ok, result = pcall(fn)
	h:close()
	if ok then return result end
	return { ok = false, error = "操作未完成，请回读状态" }
end

local function atomic(file, raw)
	local tmp = file .. ".new." .. nix.getpid()
	local ok = fs.writefile(tmp, raw) and fs.chmod(tmp, "600") and fs.readfile(tmp) == raw and fs.rename(tmp, file)
	if not ok then fs.unlink(tmp) end
	return ok and fs.readfile(file) == raw
end

local function cleanFile(file)
	return type(file) == "string" and file:match("%.yaml$") and not file:find("[/\\%c]") and not file:find("%.%.") and (fs.lstat(dir .. file) or {}).type == "reg"
end

local function changeExclusion(name, want)
	if name == "" or name:find("%c") then return { ok = false, error = "无效节点" } end
	local set = core.excluded()
	local exists = set[name]
	for l in (fs.readfile("/etc/openclash/merged.map") or ""):gmatch("[^\r\n]+") do
		if l:match("^(.*)|[^|]*$") == name then exists = true; break end
	end
	if not exists then return { ok = false, error = "节点不在清单" } end
	set[name] = want
	local list = {}
	for v, on in pairs(set) do if on then list[#list + 1] = v end end
	table.sort(list)
	local raw = table.concat(list, "\n") .. (#list > 0 and "\n" or "")
	return { ok = not not atomic(EXCL_FILE, raw), excluded = want }
end

local QTA_CACHE = "/tmp/subctl_quota.json"

local function read_quota_cache()
	if not fs.access(QTA_CACHE) then return {} end
	local ok, d = pcall(j.parse, fs.readfile(QTA_CACHE) or "{}")
	if ok and type(d) == "table" then return d end
	return {}
end

local function write_quota_cache(t)
	return atomic(QTA_CACHE, j.stringify(t))
end

local function fetch_quota(name)
	local uci = require("luci.model.uci").cursor()
	local url, ua = nil, "clash"
	uci:foreach("openclash", "config_subscribe", function(s)
		if s.name == name then
			url = s.address
			if s.sub_ua and s.sub_ua ~= "" then ua = s.sub_ua end
			return false
		end
	end)
	if type(url) ~= "string" or not url:match("^https?://") or url:find("%c") then return nil end
	if type(ua) ~= "string" or ua:find("%c") then return nil end
	local function option(v) return '"' .. v:gsub('([\\"])', "\\%1") .. '"' end
	local tmp = "/tmp/dsh-quota-" .. nix.getpid()
	local h = io.popen('umask 077; curl -q -fsI -m 8 -K - 2>/dev/null | grep -i "^subscription-userinfo:" | head -n 1 > ' .. tmp, "w")
	if not h then return nil end
	h:write("user-agent = " .. option(ua) .. "\nurl = " .. option(url) .. "\n")
	h:close()
	local raw = fs.readfile(tmp)
	fs.unlink(tmp)
	if not raw or raw == "" then return nil end
	local fields = {}
	for key, value in raw:lower():gmatch("([a-z]+)%s*=%s*([^;%s]+)") do fields[key] = value end
	local function counter(k)
		if not fields[k] then return 0 end
		return fields[k]:match("^%d+$") and tonumber(fields[k]) or nil
	end
	local up, dn, exp = counter("upload"), counter("download"), counter("expire")
	if not up or not dn or not exp then return nil end
	local unlimited = fields.total == "unlimited" or fields.unlimited == "true"
	local tot = unlimited and 0 or counter("total")
	if not tot or (tot == 0 and not unlimited) then return nil end
	return { upload = up, download = dn, total = tot, expire = exp, unlimited = unlimited }
end

local function counts(files, stats, real)
	local args, parts = {}, {}
	for _, f in ipairs(files) do
		local st = stats[f]
		local flag = real[f] and f ~= "merged.yaml" and real[f].enabled ~= "0" and "1" or "0"
		parts[#parts + 1] = table.concat({ flag, #f, f, st.ino, st.size, st.mtime, st.ctime }, ":")
		args[#args + 1] = flag .. " " .. core.quote(dir .. f)
	end
	local key = table.concat(parts, ";")
	local file = "/tmp/dsh-counts-b3.json"
	local cache = core.parse(fs.readfile(file))
	if cache and cache.key == key and type(cache.list) == "table" and #cache.list == #files then
		return cache.list, cache.unique
	end
	local raw = sys.exec("ruby /usr/share/openclash/b3_counts.rb " .. table.concat(args, " ") .. " 2>/dev/null") or ""
	local list = {}
	for n in raw:gmatch("[^\r\n]+") do list[#list + 1] = tonumber(n) or -1 end
	if #list ~= #files + 1 then return {}, -1 end
	local unique = table.remove(list)
	atomic(file, j.stringify({ key = key, list = list, unique = unique }))
	return list, unique
end

local function effective(active, used)
	if active ~= dir .. "merged.yaml" then return nil end
	local p = core.proxies()
	if not p or not p["自动选择"] or not p["故障转移"] then return nil end
	local n = 0
	for name, obj in pairs(p) do
		if used[name] or (name:match("^%[S%d+%] ") and not obj.all) then n = n + 1 end
	end
	return n
end

function subs_json(wantAll, only, overview)
	local u = require("luci.model.uci").cursor()
	local active = u:get("openclash", "config", "config_path") or ""
	local real, used, mapped = {}, {}, {}
	u:foreach("openclash", "config_subscribe", function(s) if s.name then real[s.name .. ".yaml"] = s end end)
	for line in (fs.readfile("/etc/openclash/merged.map") or ""):gmatch("[^\r\n]+") do
		local name, src = line:match("^(.*)|([^|]+)$")
		if src then used[src] = true; mapped[name] = true end
	end
	local files, stats = {}, {}
	for f in fs.dir(dir) do if cleanFile(f) then files[#files + 1] = f; stats[f] = fs.stat(dir .. f) end end
	table.sort(files)
	local sizes, unique = counts(files, stats, real)
	local missing, missingEnabled = 0, 0
	for f, s in pairs(real) do
		if f ~= "merged.yaml" and not stats[f] then
			missing = missing + 1
			if s.enabled ~= "0" then unique = -1; missingEnabled = missingEnabled + 1 end
		end
	end
	local cache = read_quota_cache()
	local list = {}
	local now = os.time()
	for i, f in ipairs(files) do
		local source = real[f] ~= nil and f ~= "merged.yaml"
		local name = f:gsub("%.yaml$", "")
		local q = source and cache[name] or nil
		local failed = false
		if source and ((only and only ~= "" and f == only) or ((not only or only == "") and wantAll and (not q or now - (q.ts or 0) > 600))) then
			local value = fetch_quota(name)
			if value then
				value.ts = os.time()
				local saved = locked("quota", function() local t = read_quota_cache(); t[name] = value; return write_quota_cache(t) end)
				failed = saved ~= true
				if not failed then q = value end
			else
				failed = true
			end
		end
		if q and (q.expire or 0) > 0 then q.remain_days = math.floor((q.expire - now) / 86400) end
		list[#list + 1] = {
			file = f, name = name, nodes = sizes[i] or -1, mtime = stats[f].mtime, size = stats[f].size,
			active = dir .. f == active, source = source, enabled = not source or (real[f].enabled or "1") ~= "0",
			participating = used[dir .. f] or false, quota = q, failed = failed,
			protected = (not source or dir .. f == active)
		}
	end
	table.sort(list, function(a, b) if a.active ~= b.active then return a.active end; return a.file < b.file end)
	local live = overview and (not only or only == "") and next(mapped) and effective(active, mapped) or nil
	return j.stringify({ ts = now, configs = list, unique = unique, loaded = live, missing = missing, missingEnabled = missingEnabled > 0 })
end

local function status()
	local u = require("luci.model.uci").cursor()
	local cfg = core.get("/configs") or {}
	local ver = core.get("/version") or {}
	local panel = u:get("openclash", "config", "dashboard_type") or "yacd"
	local paths = { metacubexd = "/ui/metacubexd/#/proxies", zashboard = "/ui/zashboard/#/proxies" }
	local d = {
		core = { alive = not not (cfg.mode and ver.version), version = ver.version or "" },
		active = {}, configs = {},
		ports = { mixed = cfg["mixed-port"], http = cfg.port, socks = cfg["socks-port"], controller = tonumber(u:get("openclash", "config", "cn_port")) or 9090 },
		last_switch = tonumber((fs.readfile("/etc/openclash/sub_failover.state.lastswitch"))) or 0,
		dashboard = { url = paths[panel] or "/ui/#/proxies" }
	}
	for _, x in ipairs(j.parse(subs_json(false)).configs) do
		d.configs[#d.configs + 1] = { file = x.file, name = x.name, active = x.active, enabled = x.enabled, nodes = x.nodes, participating = x.participating, cooldown_until = 0 }
		if x.active then d.active = { name = x.name, path = dir .. x.file } end
	end
	return reply(d)
end

local function emit_page(path)
	http.prepare_content("text/html; charset=utf-8")
	local f = io.open(path, "r")
	if not f then
		http.write("<h2>页面文件缺失: " .. path .. "</h2>")
		return
	end
	local body = f:read("*a") or ""
	f:close()
	http.header("Cache-Control", "private, no-store")
	local token = require("luci.dispatcher").context.authtoken or ""
	http.write((body:gsub("__LUCI_CSRF__", function() return core.encode(token) end)))
end

function page_main() emit_page("/usr/lib/lua/luci/view/subctl/main.htm") end
function page_pool() emit_page("/usr/lib/lua/luci/view/subctl/nodes.htm") end
function page_conn() emit_page("/usr/lib/lua/luci/view/subctl/conns.htm") end

local function start(action)
	local cmd
	if action == "remerge" or action == "preview" then
		cmd = "sh " .. MERGE_SH .. " --preview"
	elseif action == "apply" then
		cmd = "sh " .. MERGE_SH .. " --apply"
	elseif action == "refresh" then
		cmd = "sh " .. MERGE_SH .. " --refresh"
	elseif action == "restart" then
		cmd = "sh " .. MERGE_SH .. " --restart"
	elseif action == "usesub" then
		local file = http.formvalue("file") or ""
		if not cleanFile(file) then return fail("无效配置") end
		cmd = "sh " .. MERGE_SH .. " --usesub " .. core.quote(file)
	else
		return fail("未知操作")
	end
	for file in fs.glob("/tmp/dsh-job-*") do
		if file:match("^/tmp/dsh%-job%-%d+%-%d+%-%d+$") and (fs.stat(file, "mtime") or os.time()) < os.time() - 86400 then
			fs.unlink(file)
		end
	end
	local job = os.time() .. "-" .. nix.getpid() .. "-" .. tostring(select(2, nix.gettimeofday()) or 0)
	local path = "/tmp/dsh-job-" .. job
	local task = "umask 077; (exec 8>/tmp/dsh-jobs.lck; if flock -n 8; then echo " .. action .. "; " .. cmd .. "; rc=$?; else echo 忙碌; rc=9; fi; echo rc=$rc; cp " .. path .. " " .. ACTION_LOG .. ") </dev/null >" .. path .. " 2>&1 &"
	if sys.call(task) ~= 0 then return fail("任务启动失败") end
	return reply({ ok = true, job = job })
end

local function runtime_stamp()
	local active = require("luci.model.uci").cursor():get("openclash", "config", "config_path") or ""
	if active:sub(1, #dir) ~= dir or not cleanFile(active:sub(#dir + 1)) then return nil end
	local file = "/etc/openclash/" .. active:sub(#dir + 1)
	local st = fs.stat(file)
	if not st or st.type ~= "reg" then return nil end
	return table.concat({ st.ino, st.mtime, st.ctime, st.size }, "-")
end

local function probe(name)
	local expected = http.formvalue("revision")
	if expected and expected ~= runtime_stamp() then return reply({ stale = true }) end
	for i = 1, 4 do
		local h = nix.open("/tmp/dsh-b3-probe-" .. i .. ".lock", "w", "600")
		if not h then return fail("测速队列不可用") end
		if h:lock("tlock") then
			local ok, d, code = pcall(core.get, "/proxies/" .. core.encode(name) .. "/delay?timeout=5000&url=" .. core.encode("http://www.gstatic.com/generate_204"))
			h:close()
			if expected and expected ~= runtime_stamp() then return reply({ stale = true }) end
			if ok and code == 504 then return reply({ delay = 0, reason = "timeout" }) end
			if ok and code == 503 then return reply({ delay = 0, reason = "error" }) end
			if not ok or code ~= 200 or type(d) ~= "table" or type(d.delay) ~= "number" or d.delay <= 0 then return fail("测速未确认") end
			return reply({ delay = d.delay })
		end
		h:close()
	end
	return reply({ busy = true })
end

-- Single-node isolated download speed test (POST + CSRF only, global lock = 1).
-- Runs an ephemeral 1-node clash_meta with skgid=65534 to bypass transparent proxy.
local SPD_URL  = "https://dl.google.com/chrome/install/GoogleChromeStandaloneEnterprise64.msi"
local SPD_HOST = "dl.google.com"
local SPD_SCRIPT = [=[
set -eu
umask 077
cfg_path="$1"
node_name="$2"
url="$3"
if [ "$node_name" = "DIRECT" ]; then
  ruby -e 'Process::GID.change_privilege(65534); exec(*ARGV)' curl -sS -o /dev/null --noproxy '*' --connect-timeout 4 --max-time 6 -r 0-10485759 -w '%{http_code}\t%{size_download}\t%{time_starttransfer}\t%{time_total}\t%{speed_download}\n' "$url" || true
  exit 0
fi
w=$(mktemp -d /tmp/dsh-spd.XXXXXX)
chmod 700 "$w"
pid=""
cleanup() {
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf "$w"
}
trap cleanup EXIT HUP INT TERM
ruby -ryaml -e '
  doc = YAML.safe_load_file(ARGV[0], aliases: true)
  node = doc.fetch("proxies").find { |p| p["name"] == ARGV[1] }
  unless node
    puts "MISSING"
    exit 3
  end
  cfg = {
    "mixed-port" => 17899,
    "bind-address" => "127.0.0.1",
    "allow-lan" => false,
    "mode" => "global",
    "log-level" => "silent",
    "ipv6" => false,
    "dns" => {
      "enable" => true,
      "ipv6" => false,
      "enhanced-mode" => "normal",
      "nameserver" => ["223.5.5.5", "119.29.29.29"],
      "proxy-server-nameserver" => ["223.5.5.5", "119.29.29.29"]
    },
    "proxies" => [node],
    "proxy-groups" => [{ "name" => "GLOBAL", "type" => "select", "proxies" => [node["name"]] }]
  }
  File.write(ARGV[2], YAML.dump(cfg))
' "$cfg_path" "$node_name" "$w/cfg.yaml"
ruby -e 'Process::GID.change_privilege(65534); exec("/etc/openclash/core/clash_meta", "-d", ARGV[0], "-f", ARGV[1])' "$w" "$w/cfg.yaml" >/dev/null 2>&1 &
pid=$!
lua -e '
  local nix = require("nixio")
  for _ = 1, 80 do
    local s = nix.socket("inet", "stream")
    if s and s:connect("127.0.0.1", 17899) then s:close(); os.exit(0) end
    if s then s:close() end
    nix.nanosleep(0, 50000000)
  end
  os.exit(4)
'
curl -sS -o /dev/null --proxy http://127.0.0.1:17899 --connect-timeout 4 --max-time 6 -r 0-10485759 -w '%{http_code}\t%{size_download}\t%{time_starttransfer}\t%{time_total}\t%{speed_download}\n' "$url" || true
]=]

local function speedtest(name)
	local expected = http.formvalue("revision")
	if expected and expected ~= runtime_stamp() then return reply({ ok = true, stale = true }) end
	local h = nix.open("/tmp/dsh-b3-speedtest.lock", "w", "600")
	if not h then return fail("下载测速队列不可用") end
	if not h:lock("tlock") then h:close(); return reply({ ok = true, busy = true }) end
	local ok, out = pcall(function()
		local active = require("luci.model.uci").cursor():get("openclash", "config", "config_path") or ""
		if active:sub(1, #dir) ~= dir or not cleanFile(active:sub(#dir + 1)) then return nil, "运行配置不可用" end
		local cfg_path = "/etc/openclash/" .. active:sub(#dir + 1)
		local st = fs.stat(cfg_path)
		if not st or st.type ~= "reg" then return nil, "运行配置不可用" end
		return sys.exec("timeout 16 sh -c " .. core.quote(SPD_SCRIPT) .. " _ " .. core.quote(cfg_path) .. " " .. core.quote(name) .. " " .. core.quote(SPD_URL) .. " 2>/dev/null") or ""
	end)
	h:close()
	if expected and expected ~= runtime_stamp() then return reply({ ok = true, stale = true }) end
	if not ok or type(out) ~= "string" then return fail("下载测速执行失败") end
	if out:find("MISSING", 1, true) then return fail("节点未加载") end
	local last
	for line in out:gmatch("[^\r\n]+") do
		if line:find("\t", 1, true) then last = line end
	end
	if not last then return reply({ ok = true, bps = 0, bytes = 0, reason = "timeout" }) end
	local c, b, tf, el, sp = last:match("^([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)\t([^\t]+)$")
	local code, bytes, ttfb, elapsed, speed_dl = tonumber(c) or 0, tonumber(b) or 0, tonumber(tf) or 0, tonumber(el) or 0, tonumber(sp) or 0
	if bytes >= 65536 and (code == 200 or code == 206) then
		local transfer = elapsed - ttfb
		local bps = (transfer >= 0.05) and math.floor(bytes / transfer) or math.floor(speed_dl)
		return reply({
			ok = true, bps = bps, bytes = math.floor(bytes),
			elapsed = math.floor(elapsed * 100 + 0.5) / 100,
			ttfb = math.floor(ttfb * 100 + 0.5) / 100,
			host = SPD_HOST
		})
	elseif code == 0 then
		return reply({ ok = true, bps = 0, bytes = math.floor(bytes), reason = "timeout" })
	else
		return reply({ ok = true, bps = 0, bytes = math.floor(bytes), reason = "error", code = code })
	end
end

local allowed = { status = 1, connections = 1, nodes = 1, members = 1, subs = 1, test = 1, unlock = 1, job = 1, log = 1 }

function api()
	local action = http.formvalue("action") or "status"
	http.header("Cache-Control", "private, no-store")
	if not allowed[action] then
		local dsp = require("luci.dispatcher")
		if not dsp.context.authtoken or dsp.context.authtoken == "" or not dsp.test_post_security() then return end
	end
	if action == "nodes" or action == "members" then
		local revision = runtime_stamp()
		local raw = sys.exec("lua " .. NODES_LUA .. " 2>/dev/null") or ""
		if revision ~= runtime_stamp() then return fail("运行文件已切换，请刷新") end
		if revision then http.header("X-DSH-Revision", revision) end
		if action == "nodes" then
			http.prepare_content("application/json")
			http.write(raw ~= "" and raw or '{"ok":false}')
			return
		end
		local d = core.parse(raw)
		local name = http.formvalue("group")
		local members = {}
		if not d or not d.ok then return fail("核心不可用") end
		for _, g in ipairs(d.groups) do
			if g.name == name then
				for _, ref in ipairs(g.refs) do
					local item = ref < 0 and d.groups[-ref] or d.nodes[ref]
					members[#members + 1] = {
						name = item.name, kind = item.kind, delay = item.delay or 0,
						group = ref < 0, builtin = item.builtin == true,
						source = item.source or "", excluded = item.excluded == true,
						selected = item.name == g.now
					}
				end
			end
		end
		return reply({ group = name, members = members, count = #members })
	elseif action == "status" then
		return status()
	elseif action == "connections" then
		local raw, code = core.request("GET", "/connections")
		if code ~= 200 then return fail("连接状态不可用") end
		http.prepare_content("application/json")
		http.write(raw)
		return
	elseif action == "closeconn" or action == "closeall" then
		local path = "/connections"
		if action == "closeconn" then
			local cid = http.formvalue("id") or ""
			if not cid:match("^[%w%-_]+$") then return fail("连接标识无效") end
			path = path .. "/" .. cid
		end
		local _, code = core.request("DELETE", path)
		return reply({ ok = code == 204, code = code })
	elseif action == "subs" then
		http.prepare_content("application/json")
		http.write(subs_json(http.formvalue("quota") == "1", http.formvalue("file"), true))
		return
	elseif action == "select" then
		return reply(locked("mutate", function()
			local cfg = core.get("/configs")
			if not cfg or (cfg.mode ~= "rule" and cfg.mode ~= "global") then return { ok = false, error = "当前模式不支持切换" } end
			local group, name = http.formvalue("group"), http.formvalue("name")
			local manual = http.formvalue("manual")
			if manual then
				local root = cfg.mode == "rule" and "主策略" or "GLOBAL"
				local p = core.proxies()
				if group ~= root or not p or not p[root] or p[root].now ~= http.formvalue("previous") or not p["手动选择"] or p["手动选择"].now ~= manual or name ~= (cfg.mode == "rule" and "手动选择" or manual) then
					return { ok = false, error = "模式或选择已变化，请刷新后重试" }
				end
			end
			return core.select(group, name)
		end))
	elseif action == "exclude" or action == "include" then
		return reply(locked("mutate", function() return changeExclusion(http.formvalue("name") or "", action == "exclude") end))
	elseif action == "test" then
		local name = http.formvalue("name") or ""
		if name == "" or name:find("%c") then return fail("无效名称") end
		return probe(name)
	elseif action == "speedtest" then
		local name = http.formvalue("name") or ""
		if name == "" or #name > 1024 or name:find("%c") then return fail("无效名称") end
		return speedtest(name)
	elseif action == "job" then
		local job = http.formvalue("job") or ""
		if not job:match("^%d+%-%d+%-%d+$") then return fail("任务编号无效") end
		local content = fs.readfile("/tmp/dsh-job-" .. job) or ""
		local rc = tonumber(content:match("rc=(%d+)%s*$"))
		return reply({ done = rc ~= nil, ok = rc == 0, code = rc, text = content })
	elseif action == "log" then
		http.prepare_content("text/plain")
		http.write(fs.readfile(ACTION_LOG) or "")
		return
	elseif action == "unlock" then
		local svc = http.formvalue("service") or "Netflix"
		local valid = {
			["Netflix"] = 1, ["YouTube Premium"] = 1, ["Disney Plus"] = 1, ["HBO Max"] = 1,
			["Amazon Prime Video"] = 1, ["DAZN"] = 1, ["Paramount Plus"] = 1, ["Discovery Plus"] = 1,
			["Bilibili"] = 1, ["TVB Anywhere+"] = 1, ["Spotify"] = 1, ["Steam"] = 1,
			["Claude"] = 1, ["Gemini"] = 1, ["Google"] = 1, ["OpenAI"] = 1, ["Bahamut Anime"] = 1
		}
		if not valid[svc] then return fail("未知服务") end
		local tmp = "/tmp/dsh-unlock-" .. nix.getpid()
		local ok_run = pcall(sys.call, "umask 077; timeout 45 lua /usr/share/openclash/openclash_streaming_unlock.lua " .. core.quote(svc) .. " check > " .. core.quote(tmp) .. " 2>/dev/null")
		local out = ok_run and fs.readfile(tmp) or ""
		fs.unlink(tmp)
		local result = core.parse(out)
		if not result or result.service ~= svc or type(result.st) ~= "number" then return fail("检测结果未确认") end
		return reply({
			service = svc, st = result.st,
			region = type(result.region) == "string" and result.region or "",
			node = type(result.node) == "string" and result.node or ""
		})
	end
	return start(action)
end
