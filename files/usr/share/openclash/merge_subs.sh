#!/bin/sh
# Portable OpenClash multi-subscription merge & hot-reload script.
# Usage:
#   merge_subs.sh --preview
#   merge_subs.sh --apply
#   merge_subs.sh --refresh          (pull latest subscriptions then --apply)
#   merge_subs.sh --usesub <file>    (switch active config & restart OpenClash)
#   merge_subs.sh --restart          (restart OpenClash)
set -eu
umask 077

OUT_CFG=/etc/openclash/config/merged.yaml
OUT_RT=/etc/openclash/merged.yaml
OUT_MAP=/etc/openclash/merged.map
EXCL_FILE=/etc/openclash/merged.exclude
PRESETS_CONF=/etc/openclash/subctl_presets.conf
MERGE_RB=/usr/share/openclash/subctl_merge.rb
CORE_LUA=/usr/share/openclash/dsh_core.lua
LOCK_FILE=/tmp/subctl-merge.lock

find_core() {
    for bin in /etc/openclash/core/clash_meta /etc/openclash/core/clash_tun /etc/openclash/core/clash; do
        if [ -x "$bin" ]; then
            echo "$bin"
            return 0
        fi
    done
    return 1
}

list_sources() {
    lua -e '
local u = require("uci").cursor()
local fs = require("nixio.fs")
local seen = {}
u:foreach("openclash", "config_subscribe", function(s)
  if (s.enabled or "1") ~= "0" and s.name and s.name ~= "" and s.name ~= "merged" then
    local p = "/etc/openclash/config/" .. s.name .. ".yaml"
    if not seen[p] and fs.access(p) then
      seen[p] = true
      print(p)
    end
  end
end)
'
}

snapshot_choices() {
    lua - "$1" <<'LUA'
local c = dofile('/usr/share/openclash/dsh_core.lua')
local out = arg[1]
local p = c.proxies()
if not p then os.exit(0) end
local f = assert(io.open(out, 'w'))
for name, obj in pairs(p) do
  if type(obj) == 'table' and obj.type == 'Selector' and type(obj.now) == 'string' and obj.now ~= '' then
    f:write(name .. '\t' .. obj.now .. '\n')
  end
end
f:close()
LUA
}

restore_choices() {
    lua - "$1" <<'LUA'
local c = dofile('/usr/share/openclash/dsh_core.lua')
local path = arg[1]
local f = io.open(path, 'r')
if not f then os.exit(0) end
local restored = 0
for line in f:lines() do
  local g, m = line:match('^([^\t]+)\t([^\t]+)$')
  if g and m then
    local r = c.select(g, m)
    if r and r.ok then restored = restored + 1 end
  end
end
f:close()
print('restored_choices=' .. restored)
LUA
}

hot_reload() {
    lua - "$1" <<'LUA'
local c = dofile('/usr/share/openclash/dsh_core.lua')
local target = arg[1]
local raw, code = c.request('PUT', '/configs?force=true', { path = target })
if code == 204 or code == 200 then
  print('hot_reload=ok code=' .. tostring(code))
  os.exit(0)
else
  io.stderr:write('hot_reload_failed code=' .. tostring(code) .. ' body=' .. tostring(raw) .. '\n')
  os.exit(1)
end
LUA
}

ACTION="${1:---preview}"

case "$ACTION" in
    --restart)
        echo "正在重启 OpenClash..."
        /etc/init.d/openclash restart
        echo "OpenClash 已重启"
        exit 0
        ;;
    --usesub)
        FILE="${2:-}"
        case "$FILE" in
            ''|*/*|*..*) echo "无效的配置文件名"; exit 2 ;;
            *.yaml) ;;
            *) echo "仅支持 .yaml 配置文件"; exit 2 ;;
        esac
        TARGET="/etc/openclash/config/$FILE"
        [ -f "$TARGET" ] || { echo "文件不存在: $TARGET"; exit 2; }
        uci set openclash.config.config_path="$TARGET"
        uci commit openclash
        /etc/init.d/openclash restart
        echo "已切换到 $FILE 并重启 OpenClash"
        exit 0
        ;;
    --refresh|--preview|--apply)
        ;;
    *)
        echo "用法: $0 [--preview|--apply|--refresh|--usesub <file.yaml>|--restart]"
        exit 2
        ;;
esac

exec 9>"$LOCK_FILE"
flock -n 9 || { echo "已有合并任务正在运行，请稍候"; exit 9; }

if [ "$ACTION" = "--refresh" ]; then
    echo "正在拉取最新订阅..."
    if [ -x /usr/share/openclash/openclash.sh ]; then
        /usr/share/openclash/openclash.sh '' norestart >/dev/null 2>&1 || echo "部分订阅更新返回非零状态，继续合并已有本地订阅"
    else
        echo "未找到 /usr/share/openclash/openclash.sh，跳过拉取步骤"
    fi
fi

WORK=$(mktemp -d /tmp/subctl-merge.XXXXXX)
trap 'rm -rf "$WORK"' EXIT HUP INT TERM

list_sources > "$WORK/sources.txt"
if [ ! -s "$WORK/sources.txt" ]; then
    echo "未找到已启用的订阅文件（请先在 OpenClash 中添加并更新至少一个订阅）"
    exit 3
fi

SUMMARY=$(ruby "$MERGE_RB" "$WORK/sources.txt" "$WORK/candidate.yaml" "$WORK/candidate.map" "$EXCL_FILE" "$PRESETS_CONF")
echo "$SUMMARY"

CORE_BIN=$(find_core || true)
if [ -n "$CORE_BIN" ]; then
    if ! SAFE_PATHS=/usr/share/openclash:/etc/ssl "$CORE_BIN" -t -d /etc/openclash -f "$WORK/candidate.yaml" > "$WORK/core_check.log" 2>&1; then
        echo "核心配置校验失败，未写入线上配置："
        tail -n 20 "$WORK/core_check.log"
        exit 4
    fi
    echo "核心配置校验通过"
fi

if [ "$ACTION" = "--preview" ]; then
    echo "预览完成（未修改线上配置）"
    exit 0
fi

# Snapshot live choices before hot-reload
snapshot_choices "$WORK/choices.tsv" || true

# Atomic write to config/merged.yaml, merged.yaml, and merged.map
cp "$WORK/candidate.yaml" "$OUT_CFG.new.$$" && chmod 644 "$OUT_CFG.new.$$" && mv "$OUT_CFG.new.$$" "$OUT_CFG"
cp "$WORK/candidate.map" "$OUT_MAP.new.$$" && chmod 644 "$OUT_MAP.new.$$" && mv "$OUT_MAP.new.$$" "$OUT_MAP"

CUR_PATH=$(uci -q get openclash.config.config_path 2>/dev/null || true)
if [ "$CUR_PATH" != "$OUT_CFG" ]; then
    uci set openclash.config.config_path="$OUT_CFG"
    uci commit openclash
    echo "已将 OpenClash 活动配置切换为 $OUT_CFG，正在重启 OpenClash..."
    /etc/init.d/openclash restart
    echo "合并完成并已启动合并配置"
    exit 0
fi

# Preserve runtime secret/external-controller from existing /etc/openclash/merged.yaml if present
if [ -f "$OUT_RT" ]; then
    ruby -ryaml -e '
      cur = YAML.safe_load_file(ARGV[0], aliases: true)
      cand = YAML.safe_load_file(ARGV[1], aliases: true)
      %w[secret external-controller external-ui mixed-port port socks-port redir-port tproxy-port allow-lan bind-address dns tun].each do |k|
        cand[k] = cur[k] if cur.is_a?(Hash) && cur.key?(k)
      end
      File.write(ARGV[2], YAML.dump(cand))
    ' "$OUT_RT" "$WORK/candidate.yaml" "$WORK/runtime.yaml"
    cp "$WORK/runtime.yaml" "$OUT_RT.new.$$" && chmod 644 "$OUT_RT.new.$$" && mv "$OUT_RT.new.$$" "$OUT_RT"
else
    cp "$WORK/candidate.yaml" "$OUT_RT.new.$$" && chmod 644 "$OUT_RT.new.$$" && mv "$OUT_RT.new.$$" "$OUT_RT"
fi

if hot_reload "$OUT_RT"; then
    restore_choices "$WORK/choices.tsv" || true
    echo "合并完成并已热重载核心（未重启进程）"
else
    echo "热重载未确认，正在通过重启 OpenClash 生效..."
    /etc/init.d/openclash restart
    echo "合并完成并已重启生效"
fi
