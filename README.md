# OpenClash SubCtl — OpenWrt 多订阅合并与节点池增强面板

面向 **OpenWrt + OpenClash（Mihomo / `clash_meta` 内核）** 的独立可移植订阅合并工具与 LuCI 增强面板。无需改动 OpenClash 上游核心脚本，支持一键安装与一键卸载还原。

> **隐私与安全声明**：本仓库不包含任何个人订阅链接、节点配置、机场名称或路由器密钥。所有订阅与密钥均在用户路由器本地动态读取。

---

## 功能特性

- **多订阅自动去重合并**：自动读取 OpenClash 中所有已启用的订阅，按节点连接参数去重、过滤流量/到期信息伪节点、按来源标记 `[S1] / [S2] ...`，并支持独立排除清单（`/etc/openclash/merged.exclude`）。
- **零重启热重载**：合并后先通过 `clash_meta -t` 预检，再通过 Mihomo REST API 热重载并自动恢复各策略组原有选择，不中断现有服务。
- **嵌套可折叠策略组（可选预设）**：
  - **AI**：`AI 默认` / `OpenAI` / `Claude` / `Gemini` / `Grok`
  - **谷歌**：`谷歌服务` / `谷歌下载`
  - **Apple**：`Apple` / `APP Store`
  - **流媒体**：`流媒体默认` / `YouTube` / `Netflix` / `Disney+` / `Spotify` / `Tiktok`（国内 Bilibili 保持直连）
  - **其他**：`Telegram`、`Github`、`Minecraft`
  - 每个预设均可在 `/etc/openclash/subctl_presets.conf` 中自由开关，也可选择极简基础模式（仅保留 `主策略 / 自动选择 / 故障转移 / 手动选择`）。
- **高性能「节点池」LuCI 面板**：
  - 虚拟滚动支持数百上千节点流畅渲染、支持汉字/全拼/拼音首字母搜索、地区筛选与排序、昼夜模式切换。
  - **4 并发延迟测速**与批量重试。
  - **单节点独立下载速度测试**（`谷歌下载` / `APP Store` 卡片自带「下测」按钮，使用独立临时单节点内核 + `skgid=65534` 绕过透明代理，不干扰当前上网）。
  - **流媒体 / AI 服务可用性检测**（修复了 OpenWrt `ucode` LuCI 环境下 `io.popen` 被 `SIGCHLD/EINTR` 中断导致「检测未确认」的问题）。
- **实时连接管理页**：查看实时速率、按条件筛选连接、单条或一键断开连接。

---

## 环境要求

1. 路由器运行 **OpenWrt**，已安装并初始化 **luci-app-openclash**（推荐 **Mihomo / `clash_meta`** 内核）。
2. 路由器已安装 `lua`、`ruby`、`curl`（OpenClash 正常运行时均已自带）。
3. 至少已在 OpenClash 中添加并成功更新 **1 个以上**订阅（位于 `/etc/openclash/config/*.yaml`）。
4. 建议路由器可用内存 ≥ 128 MB、`/tmp` 可用空间 ≥ 64 MB。

---

## 快速安装

### 方式一：SSH 一键安装（推荐）

通过 SSH 登录路由器后执行：

```sh
cd /tmp
rm -rf openclash-subctl openclash-subctl.tar.gz
curl -fsSL https://github.com/xjin1070/openclash-subctl/archive/refs/heads/main.tar.gz -o openclash-subctl.tar.gz
tar -xzf openclash-subctl.tar.gz
cd openclash-subctl-main

# 完整模式安装（包含 AI / 谷歌 / Apple / 流媒体 / Minecraft / Telegram / Github 预设）
sh install.sh --presets=all

# 或者极简模式安装（仅基础多订阅合并，不含自定义分流组）
# sh install.sh --presets=basic
```

安装完成后，首次合并并启用合并配置：

```sh
sh /usr/share/openclash/merge_subs.sh --apply
```

> 也可以在安装时直接加上 `--apply` 参数一步到位：`sh install.sh --presets=all --apply`

### 打开页面

安装完成后清理了 LuCI 缓存，直接刷新路由器后台即可在 **服务 → OpenClash** 下看到或通过以下路径访问：

- **订阅控制**：`http://<路由器IP>/cgi-bin/luci/admin/services/openclash/subctl`
- **节点池**：`http://<路由器IP>/cgi-bin/luci/admin/services/openclash/subctl_nodes`
- **实时连接**：`http://<路由器IP>/cgi-bin/luci/admin/services/openclash/subctl_conn`

---

## 自定义策略组预设

安装后会生成 `/etc/openclash/subctl_presets.conf`，可随时编辑开关（`1` 启用，`0` 关闭）：

```ini
ENABLE_AI=1          # AI 默认 / OpenAI / Claude / Gemini / Grok
ENABLE_GOOGLE=1      # 谷歌服务 / 谷歌下载
ENABLE_APPLE=1       # Apple / APP Store
ENABLE_STREAMING=1   # 流媒体默认 / YouTube / Netflix / Disney+ / Spotify / Tiktok
ENABLE_MINECRAFT=1   # Minecraft
ENABLE_SOCIAL=1      # Telegram / Github
```

修改后在网页 **「订阅控制」** 点击 **「立即合并并热重载」**，或在 SSH 执行：

```sh
sh /usr/share/openclash/merge_subs.sh --apply
```

---

## 卸载与还原

```sh
cd /tmp/openclash-subctl-main
sh uninstall.sh
```

- 自动移除本工具安装的所有文件，并从 `/etc/openclash/subctl-backup/` 恢复任何原有的同名文件。
- **不会删除**你的订阅文件和 `/etc/openclash/config/merged.yaml`。

---

## 给 AI 助手的自动化安装指南

如果你希望让你的 AI 编程助手（如 Antigravity、Codex、Claude Code、Cursor 等）通过 SSH 帮你自动安装、适配并验证，可以直接把下面这段指令发给它：

```text
请帮我把 GitHub 仓库 https://github.com/xjin1070/openclash-subctl 安装到我的 OpenWrt 路由器上。

要求：
1. 先通过 SSH 检查我的路由器环境：OpenWrt 版本、luci-app-openclash 版本、/etc/openclash/core/ 下的内核类型、ruby/lua/curl 是否存在、/etc/openclash/config/ 下的现有订阅文件，以及当前运行中的 OpenClash 配置和内存/tmp 剩余空间。
2. 先下载并运行仓库里的离线自检 `ruby tests/verify_merge.rb`，确认合并脚本在我的路由器 Ruby 环境下正常通过。
3. 询问我想要完整预设（--presets=all：含 AI/谷歌/Apple/流媒体/Minecraft/Telegram/Github）还是基础合并（--presets=basic），再执行 `sh install.sh`。
4. 先运行 `sh /usr/share/openclash/merge_subs.sh --preview` 验证合并结果和 `clash_meta -t` 核心校验通过，给我看摘要后再执行 `--apply` 生效。
5. 安装完成后验证：
   - Mihomo 核心在线且所有策略组、规则正常加载；
   - `subctl_nodes.lua` 返回有效 JSON；
   - 流媒体解锁检测（`action=unlock`）与单节点延迟测速正常工作；
   - 切勿修改我的 Wi-Fi、DNS、防火墙等无关配置，也不要在日志中打印我的订阅链接、密码或密钥。
```

---

## 仓库目录结构

```text
openclash-subctl/
├── install.sh                                         # 通用一键安装脚本（含环境检查与自动备份）
├── uninstall.sh                                       # 一键卸载还原脚本
├── config/
│   └── subctl_presets.conf.example                    # 策略组预设开关模板
├── files/
│   ├── usr/share/openclash/
│   │   ├── subctl_merge.rb                            # 纯 Ruby 多订阅合并与策略组/规则生成
│   │   ├── merge_subs.sh                              # 合并、校验、热重载与选择恢复入口
│   │   ├── dsh_core.lua                               # Mihomo 本地 REST API 客户端
│   │   ├── subctl_nodes.lua                           # 节点池 JSON 快照生成
│   │   ├── subctl_status.sh                           # 核心与订阅状态采集
│   │   └── b3_counts.rb                               # 订阅节点去重计数
│   ├── usr/lib/lua/luci/controller/
│   │   └── subctl.lua                                 # LuCI 后端 API（节点池/测速/下载测速/解锁检测/连接）
│   ├── usr/lib/lua/luci/view/subctl/
│   │   ├── main.htm                                   # 订阅控制页
│   │   ├── nodes.htm                                  # 节点池页（虚拟滚动/拼音搜索/嵌套分组/下载测速）
│   │   └── conns.htm                                  # 实时连接页
│   └── www/luci-static/resources/openclash/
│       └── b3_pinyin.js                               # 汉字拼音检索字典
└── tests/
    └── verify_merge.rb                                # 离线合成测试（零敏感数据，兼容 OpenWrt Ruby）
```

## 常见问题

1. **点击「下载测速（下测）」提示失败或超时？**
   - 下载测速需要 `/etc/openclash/core/clash_meta` 内核支持，并默认使用 GID `65534`（`nogroup`）绕过 OpenClash 透明代理。如果系统未配置 `skgid 65534` 放行规则或内核路径不同，可在 `subctl.lua` 中按实际路径调整。
2. **合并后某些订阅节点被过滤掉了？**
   - 工具会自动过滤名称包含 `剩余流量 / 到期 / 官网 / 客服 / Traffic / Expire` 等字样的信息伪节点，并对参数完全相同的重复节点去重。
3. **升级 OpenClash 后页面打不开？**
   - OpenClash 升级通常不会覆盖 `subctl` 文件；若 LuCI 缓存失效，执行 `rm -f /tmp/luci-indexcache*` 或重新运行 `sh install.sh` 即可（不会覆盖你已修改的 `subctl_presets.conf`）。

## License

[MIT](LICENSE)
