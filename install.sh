#!/bin/sh
# Portable installer for OpenClash SubCtl on OpenWrt routers.
# Usage:
#   sh install.sh [--presets=all|basic] [--apply]
set -eu

PRESETS="all"
DO_APPLY=0

for arg in "$@"; do
    case "$arg" in
        --presets=all)   PRESETS="all" ;;
        --presets=basic) PRESETS="basic" ;;
        --apply)         DO_APPLY=1 ;;
        -h|--help)
            echo "用法: sh install.sh [--presets=all|basic] [--apply]"
            echo "  --presets=all    启用全部预设策略组（AI/谷歌/Apple/流媒体/Minecraft/Telegram/Github，默认）"
            echo "  --presets=basic  仅启用基础多订阅合并（主策略/自动选择/故障转移/手动选择）"
            echo "  --apply          安装完成后立即执行一次订阅合并并应用"
            exit 0
            ;;
        *)
            echo "未知参数: $arg" >&2
            exit 2
            ;;
    esac
done

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
FILES_DIR="$SCRIPT_DIR/files"
BACKUP_DIR="/etc/openclash/subctl-backup"
PRESETS_CONF="/etc/openclash/subctl_presets.conf"

echo "[1/5] 检查 OpenWrt 与 OpenClash 环境..."
[ "$(id -u)" = "0" ] || { echo "错误：请使用 root 权限运行"; exit 1; }
[ -d /etc/openclash/config ] || { echo "错误：未检测到 /etc/openclash/config，请先安装并初始化 luci-app-openclash"; exit 1; }
for cmd in lua ruby curl; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "错误：缺少依赖命令 $cmd"; exit 1; }
done
if ! [ -x /etc/openclash/core/clash_meta ] && ! [ -x /etc/openclash/core/clash_tun ] && ! [ -x /etc/openclash/core/clash ]; then
    echo "警告：未在 /etc/openclash/core/ 下检测到内核，安装继续但合并不做核心预检"
fi

echo "[2/5] 备份原有文件（如存在）到 $BACKUP_DIR ..."
mkdir -p "$BACKUP_DIR"
INSTALL_LIST="
/usr/share/openclash/dsh_core.lua:644
/usr/share/openclash/b3_counts.rb:644
/usr/share/openclash/subctl_nodes.lua:755
/usr/share/openclash/subctl_status.sh:755
/usr/share/openclash/subctl_merge.rb:755
/usr/share/openclash/merge_subs.sh:755
/usr/lib/lua/luci/controller/subctl.lua:644
/usr/lib/lua/luci/view/subctl/main.htm:644
/usr/lib/lua/luci/view/subctl/nodes.htm:644
/usr/lib/lua/luci/view/subctl/conns.htm:644
/www/luci-static/resources/openclash/b3_pinyin.js:644
"

for entry in $INSTALL_LIST; do
    dst=${entry%%:*}
    if [ -f "$dst" ] && [ ! -f "$BACKUP_DIR$dst" ]; then
        mkdir -p "$(dirname "$BACKUP_DIR$dst")"
        cp -p "$dst" "$BACKUP_DIR$dst"
    fi
done

echo "[3/5] 校验脚本语法并安装文件..."
ruby -c "$FILES_DIR/usr/share/openclash/subctl_merge.rb" >/dev/null
ruby -c "$FILES_DIR/usr/share/openclash/b3_counts.rb" >/dev/null
lua -e "local f,e=loadfile('$FILES_DIR/usr/lib/lua/luci/controller/subctl.lua'); assert(f,e)"
lua -e "local f,e=loadfile('$FILES_DIR/usr/share/openclash/dsh_core.lua'); assert(f,e)"
lua -e "local f,e=loadfile('$FILES_DIR/usr/share/openclash/subctl_nodes.lua'); assert(f,e)"

for entry in $INSTALL_LIST; do
    dst=${entry%%:*}
    perm=${entry##*:}
    src="$FILES_DIR$dst"
    [ -f "$src" ] || { echo "错误：安装包缺少文件 $src"; exit 1; }
    mkdir -p "$(dirname "$dst")"
    cp "$src" "$dst.new.$$"
    chmod "$perm" "$dst.new.$$"
    mv "$dst.new.$$" "$dst"
done

echo "[4/5] 写入策略组预设配置 $PRESETS_CONF ..."
if [ ! -f "$PRESETS_CONF" ]; then
    if [ "$PRESETS" = "basic" ]; then
        sed 's/=1$/=0/' "$SCRIPT_DIR/config/subctl_presets.conf.example" > "$PRESETS_CONF"
    else
        cp "$SCRIPT_DIR/config/subctl_presets.conf.example" "$PRESETS_CONF"
    fi
    chmod 644 "$PRESETS_CONF"
    echo "  已生成默认配置（模式：$PRESETS）"
else
    echo "  已保留现有配置 $PRESETS_CONF（如需重置请手动编辑）"
fi

echo "[5/5] 清理 LuCI 菜单缓存..."
rm -f /tmp/luci-indexcache* /tmp/luci-modulecache/* 2>/dev/null || true

if [ "$DO_APPLY" = "1" ]; then
    echo "正在执行首次订阅合并并应用..."
    sh /usr/share/openclash/merge_subs.sh --apply
fi

echo ""
echo "============================================================"
echo " OpenClash SubCtl 安装完成！"
echo " 入口地址："
echo "   订阅控制：http://<路由器IP>/cgi-bin/luci/admin/services/openclash/subctl"
echo "   节点池  ：http://<路由器IP>/cgi-bin/luci/admin/services/openclash/subctl_nodes"
echo "   实时连接：http://<路由器IP>/cgi-bin/luci/admin/services/openclash/subctl_conn"
echo ""
echo " 提示："
echo "   1) 如果还未合并订阅，可运行：sh /usr/share/openclash/merge_subs.sh --apply"
echo "   2) 策略组开关配置文件：$PRESETS_CONF"
echo "   3) 如需卸载并还原：sh uninstall.sh"
echo "============================================================"
