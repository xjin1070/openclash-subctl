#!/usr/bin/lua
local json=require 'luci.jsonc'
local fs=require 'nixio.fs'
local core=dofile((arg[0]:match('^(.+)/') or '.')..'/dsh_core.lua')
local p=core.proxies()
local cfg=core.get('/configs')
if not p or not cfg or type(cfg.mode)~='string' then
  print(json.stringify({ok=false,error='核心快照不可用'})); os.exit(1)
end
local mode=cfg.mode:lower()
local root=mode=='global' and 'GLOBAL' or (mode=='rule' and '主策略' or '')
local groupTypes={Selector=true,URLTest=true,Fallback=true,LoadBalance=true}
local excluded=core.excluded()
local groups,nodes,seen,byName,refs={},{},{},{},{}
local total,alive,exn,loaded=0,0,0,0
local now=os.time()
local cutoff,ceiling=os.date('!%Y-%m-%dT%H:%M:%S',now-660),os.date('!%Y-%m-%dT%H:%M:%S',now+10)
local function add(name,src,builtin,aux)
  if seen[name] then return end
  local obj=p[name] or {};local delay,ts=core.delay(obj)
  local t=ts:sub(1,19)
  if t<cutoff or t>ceiling or not (ts:find('Z$') or ts:find('%+00:00$')) then delay=0 end
  local node={name=name,source=src or '',kind=obj.type or '',delay=delay,excluded=excluded[name] or false,builtin=builtin or false,loaded=p[name]~=nil,aux=aux or false}
  seen[name]=true;nodes[#nodes+1]=node;byName[name]=#nodes
  if not builtin and not aux then
    total=total+1
    if node.loaded then loaded=loaded+1 end
    if delay>0 then alive=alive+1 end
    if node.excluded then exn=exn+1 end
  end
end
add('DIRECT','内置',true); add('REJECT','内置',true)
for line in (fs.readfile('/etc/openclash/merged.map') or ''):gmatch('[^\r\n]+') do
  local name,src=line:match('^(.*)|([^|]*)$')
  if name and name~='' then add(name,src:match('([^/]+)$') or '') end
end
-- Mark legacy lines before building group references and serializing the result.
if fs.access('/etc/openclash/dsh-b2/tx/last_committed') then
 local automatic=core.set((p['自动选择'] or {}).all)
 for name,v in pairs(p) do
  if not v.all and name:match('^%[S%d+%] ') and not automatic[name] then
   if not seen[name] then add(name,'冻结保留') end
   nodes[byName[name]].frozen=true
  end
 end
end
for name in pairs(excluded) do if not seen[name] then add(name,'已排除') end end
for name,v in pairs(p) do
  if groupTypes[v.type] and type(v.all)=='table' then
    groups[#groups+1]={name=name,kind=v.type,now=v.now or '',count=#v.all,refs={}}
    for _,m in ipairs(v.all) do
      if not seen[m] and not groupTypes[(p[m] or {}).type] then add(m,'',true,true) end
    end
  end
end
table.sort(groups,function(a,b)return a.name<b.name end)
table.sort(nodes,function(a,b) if a.builtin~=b.builtin then return a.builtin end;return a.name<b.name end)
for i,n in ipairs(nodes) do byName[n.name]=i end
for i,g in ipairs(groups) do byName[g.name]=-i end
for _,g in ipairs(groups) do
  for _,m in ipairs(p[g.name].all) do g.refs[#g.refs+1]=assert(byName[m]) end
end
local cur=mode=='direct' and 'DIRECT' or root
local visited={}
while cur and p[cur] and groupTypes[p[cur].type] do
  if visited[cur] or p[cur].type=='LoadBalance' then cur='';break end
  visited[cur]=true;cur=p[cur].now
end
local current=(cur and p[cur]) and cur or ''
print(json.stringify({ok=true,ts=os.time(),total=total,loaded=loaded,alive=alive,excluded=exn,mode=mode,root=root,current=current,groups=groups,nodes=nodes}))
