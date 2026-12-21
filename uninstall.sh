#!/bin/sh
# Uninstall OpenClash SubCtl and restore any pre-existing files from backup.
# Does NOT delete user subscriptions or merged.yaml.
set -eu

BACKUP_DIR="/etc/openclash/subctl-backup"
INSTALL_LIST="
/usr/share/openclash/dsh_core.lua
/usr/share/openclash/b3_counts.rb
/usr/share/openclash/subctl_nodes.lua
/usr/share/openclash/subctl_status.sh
/usr/share/openclash/subctl_merge.rb
/usr/share/openclash/merge_subs.sh
/usr/lib/lua/luci/controller/subctl.lua
/usr/lib/lua/luci/view/subctl/main.htm
/usr/lib/lua/luci/view/subctl/nodes.htm
/usr/lib/lua/luci/view/subctl/conns.htm
/www/luci-static/resources/openclash/b3_pinyin.js
"

echo "正在卸载 OpenClash SubCtl..."
for dst in $INSTALL_LIST; do
    if [ -f "$BACKUP_DIR$dst" ]; then
        cp -p "$BACKUP_DIR$dst" "$dst"
        echo "  已恢复原文件: $dst"
    elif [ -f "$dst" ]; then
        rm -f "$dst"
        echo "  已移除: $dst"
    fi
done

rmdir /usr/lib/lua/luci/view/subctl 2>/dev/null || true
rm -f /tmp/luci-indexcache* /tmp/luci-modulecache/* 2>/dev/null || true
echo "卸载完成（您的订阅文件和 /etc/openclash/config/merged.yaml 均已保留）。"
