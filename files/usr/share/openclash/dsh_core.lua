-- One device-local client for LuCI, the passive health observer and the release tests.
local fs = require 'nixio.fs'
local json = require 'luci.jsonc'
local M = {}
function M.quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
function M.encode(s)
  return (s:gsub('[^%w%-%._~]',function(c) return string.format('%%%02X',c:byte()) end))
end
local function pipe(cmd)
  local f=io.popen(cmd)
  if not f then return '' end
  local s=f:read('*a') or ''; f:close(); return s
end
function M.parse(s)
  local ok,obj=pcall(json.parse,s or '')
  if ok and type(obj)=='table' then return obj end
end
-- Header travels via stdin; neither the returned state nor curl argv carries credentials.
local auth=[=[(
s=$(uci -q get openclash.config.secret 2>/dev/null)
if [ -z "$s" ]; then
  p=$(uci -q get openclash.config.config_path) || exit 1
  case "$p" in /etc/openclash/config/*.yaml) ;; *) exit 1;; esac
  s=$(sed -n 's/^secret:[[:space:]]*//p' "/etc/openclash/$(basename "$p")" 2>/dev/null | head -n 1)
fi
[ -z "$s" ] || printf 'Authorization: Bearer %s\n' "$s"
) | ]=]
local port
function M.request(method,path,body)
  assert(method=='GET' or method=='PUT' or method=='DELETE')
  port=port or tonumber(pipe('uci -q get openclash.config.cn_port 2>/dev/null')) or 9090
  if port<1 or port>65535 or port%1~=0 then return '',0 end
  local cmd=auth.."curl -q -s --noproxy '*' -m 9 -H @- -H 'Content-Type: application/json' -w '\\n%{http_code}' -X "..method
  if body then cmd=cmd..' --data-binary '..M.quote(json.stringify(body)) end
  local s=pipe(cmd..' '..M.quote('http://127.0.0.1:'..port..path)..' 2>/dev/null || printf "\\n000"')
  local raw,code=s:match('^(.*)\n(%d%d%d)$')
  code=tonumber(code) or 0
  if code<200 or code>=300 then return '',code end
  return raw or '',code
end
function M.get(path)
  local raw,code=M.request('GET',path)
  return M.parse(raw),code
end
function M.proxies()
  local d=M.get('/proxies'); if d and type(d.proxies)=='table' and next(d.proxies) then return d.proxies end
end
function M.select(group,name)
  if type(group)~='string' or type(name)~='string' or group=='' or name=='' or group:find('%c') or name:find('%c') then return {ok=false,error='组名或节点名无效'} end
  local path='/proxies/'..M.encode(group)
  local before=M.get(path)
  if not before or before.type~='Selector' or type(before.all)~='table' then return {ok=false,error='组不可手选或核心未就绪'} end
  local member=false
  for _,v in ipairs(before.all) do if v==name then member=true end end
  if not member then return {ok=false,error='已不在本组，请刷新'} end
  local body,code=M.request('PUT',path,{name=name})
  local ack=M.parse(body)
  local accepted=(code==204 and body=='') or (code==200 and ack and ack.ok==true and not ack.message and not ack.error)
  local after=M.get(path)
  local actual=after and after.now or ''
  local ok=accepted and after and after.type=='Selector' and actual==name
  local out={ok=not not ok,code=code,group=group,now=actual,changed=before.now~=actual}
  if not ok then out.error=code==0 and '请求超时，未确认' or (not accepted and '核心未确认写入' or '回读不一致') end
  return out
end
function M.delay(p)
  local h=p and p.history
  local last=type(h)=='table' and h[#h]
  return last and tonumber(last.delay) or 0,last and last.time or ''
end
function M.set(list)
  local s={}; for _,v in ipairs(list or {}) do s[v]=true end; return s
end
function M.excluded()
  local s={}; for v in (fs.readfile('/etc/openclash/merged.exclude') or ''):gmatch('[^\r\n]+') do s[v]=true end; return s
end
return M
