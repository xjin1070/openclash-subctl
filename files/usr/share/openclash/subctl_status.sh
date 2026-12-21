#!/bin/sh
# subctl_status.sh — Read-only status JSON for LuCI SubCtl
set -u
LC_ALL=C
export LC_ALL

STATE=${STATE:-/etc/openclash/sub_failover.state}

jesc() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\r//g' -e 's/\t/ /g'
}

uget() { uci -q get "openclash.$1.$2" 2>/dev/null; }

active_path=$(uget config config_path)
[ -n "$active_path" ] || active_path=""

active_name=""
configs=""
first=1
for s in $(uci show openclash 2>/dev/null | sed -n 's/^\(openclash\.[^=]*\)=config_subscribe$/\1/p; s/^\(openclash\.[^=]*\)=config$/\1/p'); do
    short=${s#openclash.}
    nm=$(uget "$short" name)
    fp=$(uget "$short" filepath)
    if [ -z "$fp" ] && [ -n "$nm" ]; then fp="/etc/openclash/config/$nm.yaml"; fi
    en=$(uget "$short" enabled)
    [ -n "$en" ] || en=1
    [ -n "$fp" ] || continue
    if [ -f "$fp" ]; then
        nodes=$(awk '/^proxies:[ \t]*$/{inp=1;next} inp && /^[^ \t-]/{inp=0} inp' "$fp" 2>/dev/null | grep -cE "^[ \t]*-[ \t]*(\{|name:)")
    else
        nodes=0
    fi
    [ -n "$nodes" ] || nodes=0
    until=$(awk -F'|' -v k="openclash.$short" -v k2="$short" '$1==k||$1==k2{print $2}' "$STATE" 2>/dev/null)
    [ -n "$until" ] || until=0
    is_active=false
    [ "$fp" = "$active_path" ] && { is_active=true; active_name="$nm"; }
    case "$en" in 1|on|true|yes) enb=true ;; *) enb=false ;; esac
    if [ "$first" = 1 ]; then first=0; else configs="$configs,"; fi
    configs="$configs{\"section\":\"$(jesc "$short")\",\"name\":\"$(jesc "$nm")\",\"path\":\"$(jesc "$fp")\",\"enabled\":$enb,\"active\":$is_active,\"nodes\":$nodes,\"cooldown_until\":$until}"
done

mixed=""; http_port=""; socks=""
if [ -n "$active_path" ] && [ -f "$active_path" ]; then
    mixed=$(sed -n 's/^mixed-port:[ \t]*\([0-9]*\).*/\1/p' "$active_path" | head -n 1)
    http_port=$(sed -n 's/^port:[ \t]*\([0-9]*\).*/\1/p' "$active_path" | head -n 1)
    socks=$(sed -n 's/^socks-port:[ \t]*\([0-9]*\).*/\1/p' "$active_path" | head -n 1)
fi
cn_port=$(uget config cn_port); [ -n "$cn_port" ] || cn_port=9090

secret=$(uget config secret)
if [ -z "$secret" ] && [ -n "$active_path" ]; then
    rt="/etc/openclash/$(basename "$active_path")"
    [ -f "$rt" ] && secret=$(sed -n "s/^secret:[ \t]*//p" "$rt" | head -n 1)
fi
if [ -z "$secret" ]; then
    for f in /etc/openclash/*.yaml; do
        [ -f "$f" ] || continue
        s=$(sed -n "s/^secret:[ \t]*//p" "$f" | head -n 1)
        [ -n "$s" ] && { secret="$s"; break; }
    done
fi

ver=""
if [ -n "$secret" ]; then
    ver=$(curl -sS -m 3 --noproxy '*' -H "Authorization: Bearer $secret" "http://127.0.0.1:$cn_port/version" 2>/dev/null)
else
    ver=$(curl -sS -m 3 --noproxy '*' "http://127.0.0.1:$cn_port/version" 2>/dev/null)
fi
case "$ver" in
    *version*) alive=true; ver=$(printf '%s' "$ver" | sed -n 's/.*"version"[ \t]*:[ \t]*"\([^"]*\)".*/\1/p') ;;
    *) alive=false; ver="" ;;
esac

last_switch=$(cat "$STATE.lastswitch" 2>/dev/null)
[ -n "$last_switch" ] || last_switch=0

dash_type=$(uget config dashboard_type)
[ -n "$dash_type" ] || dash_type=yacd
case "$dash_type" in
    metacubexd) dash_url="/ui/metacubexd/#/proxies" ;;
    zashboard)  dash_url="/ui/zashboard/#/proxies" ;;
    *)          dash_url="/ui/#/proxies" ;;
esac

cat <<EOF
{"core":{"alive":$alive,"version":"$(jesc "$ver")"},
 "active":{"name":"$(jesc "$active_name")","path":"$(jesc "$active_path")"},
 "ports":{"mixed":"$(jesc "$mixed")","http":"$(jesc "$http_port")","socks":"$(jesc "$socks")","controller":"$(jesc "$cn_port")"},
 "secret":"$(jesc "$secret")",
 "last_switch":$last_switch,
 "dashboard":{"type":"$(jesc "$dash_type")","url":"$(jesc "$dash_url")"},
 "configs":[$configs]}
EOF
