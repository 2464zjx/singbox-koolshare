# singbox for Koolshare（RT-AX86U Pro 专版）

> **AI 生成声明：** 项目发起者不具备编程能力，也没有亲手编写本项目的任何一行代码。除明确标注的第三方材料外，项目新增代码、测试和文档均由 OpenAI Codex（GPT-5 系列模型）生成。本项目不提供任何担保，使用前请阅读完整的[《AI 生成声明与免责声明》](DISCLAIMER.zh-CN.md)。

> **欢迎 Fork：** 欢迎社区审查 AI 生成的代码、提交 Issue 或 Pull Request、修复缺陷、补充测试，以及在清楚标记实际支持范围的前提下适配其他机型。

这是一个可由 Koolshare 软件中心离线安装的 sing-box 插件。首版只面向下面这套已经确认的环境：

- 路由器：ASUS RT-AX86U_PRO
- 固件：ASUSWRT-Merlin `3006.102.7_2`
- 架构：`aarch64`
- 软件中心：Koolshare/rogsoft `1.9.56`
- sing-box：从官方 `v1.13.14` 源码可重复构建的纯 Go Linux ARM64 静态核心

安装程序会逐项检查这些条件，不符合时会在写入插件文件前退出。首装默认关闭；只有用户在 WebUI 中明确启用后才会启动核心和接管 IPv4 流量。

> 当前版本是非官方社区项目，也是面向真机分阶段验证的 `0.1.1` 测试版；与 sing-box/SagerNet 上游没有隶属或背书关系，不应直接扩展到其他机型或固件分支。

> `0.1.1` 修复了 `0.1.0` 在目标固件上卸载前半段错误假定 `/koolshare/bin/dbus` 存在的问题。目标机的 DBus 实际位于 `/usr/bin/dbus`；`0.1.0` 的安装和正常代理运行不受影响，但卸载中止时的状态/定时任务回滚不够可靠。已安装 `0.1.0` 的用户应先上传完整 `0.1.1` 包完成升级，再执行卸载。

## 网络边界

本版刻意保持较小的改动面：

- 仅处理主 LAN 接口转发来的 IPv4 流量。
- TCP 使用独立 `SINGBOX_TCP` 链和 `REDIRECT`，监听端口为 `12345`。
- UDP 默认关闭；用户明确启用后，才尝试加载 `xt_TPROXY`/`xt_socket` 并使用独立 `SINGBOX_UDP` 链、fwmark `0x40000000`、路由表 `233`。
- IPv6 始终直连，不创建或修改任何 `ip6tables` 规则。
- 不接管路由器自身的 `OUTPUT` 流量，不劫持 53 端口，不修改 dnsmasq、WAN、NVRAM 或系统默认路由。
- 不清空固件链；插件只创建、挂接和删除自己命名的链、ipset 和策略路由。
- 启动顺序是“配置检查 → 启动核心 → 确认核心存活 → 挂接规则”；停止顺序是“摘除规则 → 确认直连 → 停止核心”。如果无法确认规则已经摘除，程序会保留核心运行，避免把流量送往无人监听的端口。
- 监护进程在核心异常退出时立即尝试撤销插件规则。

插件还会拒绝与已启用的 fancyss、MerlinClash 或 KoolProxy 同时接管透明代理。此检查不是对所有第三方插件的完整识别，安装和测试期间仍应保持其他透明代理关闭。

## 功能

- 两个订阅地址，支持手动更新和每日定时更新。
- 支持普通 URI 列表、整体 Base64、Clash YAML、sing-box JSON 和 SIP008 JSON。
- URI 协议覆盖 Shadowsocks、VMess、VLESS、Trojan、Hysteria2、TUIC，并兼容 HTTP、SOCKS 和 AnyTLS 节点。
- 两份订阅合计最大 2 MiB、最多保留 256 个节点；解析器还限制结构深度、标量、单行和 Base64 解码大小。下载启用 TLS 证书校验，不使用 `-k`，HTTPS 地址也不允许经重定向降级到 HTTP。
- WebUI 可选择节点、国内直连/全局代理/全部直连模式、UDP、日志级别和更新时间。
- 生成候选配置后先执行 `sing-box check`；检查成功才会原子替换正在使用的配置。
- 更新失败或重启失败时恢复上一份节点和配置，并保持直连或继续使用上一份可用配置。
- WebUI 新值只在核心和透明代理规则都成功后才记为“已应用”。如果异常导致无法判断旧/新核心状态，插件会先撤销接管并显示 `recovery-required`，开机和防火墙事件不会自行重挂规则，必须由用户再次保存设置。
- WebUI 的常规配置请求不返回订阅地址，运行日志也不记录订阅 URL。地址仍以独立前缀存储在 Koolshare DBus 中；路由器 root 或已登录且主动查询相应 DBus API 的管理员仍可读取，因此它不是加密保险库。

## 目录结构

```text
singbox-project/
├── LICENSE
├── BUILD.zh-CN.md
├── INSTALL.zh-CN.md
├── README.md
├── SOURCES.md
├── TESTING.md
├── THIRD_PARTY_NOTICES.md
├── build.ps1
├── plugin/singbox/                 # 离线包根目录
│   ├── .valid                      # hnd
│   ├── version                     # 0.1.1
│   ├── install.sh
│   ├── uninstall.sh
│   ├── bin/
│   │   ├── sing-box                # 从固定源码构建的 ARM64 静态核心
│   │   └── singbox-sub             # 本项目订阅/配置辅助程序
│   ├── init.d/                     # WAN、NAT、挂载/卸载事件钩子
│   ├── scripts/                    # WebUI 后端、订阅、配置、生命周期
│   ├── webs/Module_singbox.asp
│   ├── res/icon-singbox.png
│   ├── rules/                      # 固定版本 CN 规则集和 IPv4 CIDR
│   └── licenses/                   # 许可、SBOM、构建信息与依赖清单
├── rules-source/                   # 两份 SRS 规则的可编辑 JSON 来源与重建脚本
├── tools/
│   ├── subconv/                    # singbox-sub Go 源码与离线 vendor
│   ├── build_core_source_bundle.py
│   ├── verify_core_source_bundle.py
│   ├── assemble_release.py
│   ├── package.py                  # 保留 POSIX 权限的确定性打包器
│   ├── package_source.py
│   └── verify_package.py
└── tests/
```

安装后的主要路径：

```text
/koolshare/bin/sing-box
/koolshare/bin/singbox-sub
/koolshare/scripts/singbox_*.sh
/koolshare/webs/Module_singbox.asp
/koolshare/configs/singbox/          # 节点和生成配置，卸载时保留
/koolshare/singbox/rules/
/tmp/singbox-runtime/                # PID、锁和所有权标记，重启后重建
/tmp/upload/singbox_log.txt
```

## 构建和打包

发布目录已经包含从固定上游源码构建并验证的 sing-box ARM64 静态核心。完整离线对应源码归档为 `sing-box-1.13.14-corresponding-source.tar.gz`；其中包含 Go 1.26.5、所有实际链接模块的源码、离线模块代理、构建脚本、依赖锁、SBOM 和校验清单，可逐字节重建该核心。

下面的日常项目构建只需重编本项目的 `singbox-sub` 辅助程序并打包。Windows PowerShell 中使用 Go 1.24 或更高版本：

```powershell
cd singbox-project
.\build.ps1 -Go "C:\path\to\go.exe" -Python "python"
```

脚本会运行 Go 测试、交叉编译 `linux/arm64` 的 `singbox-sub`、生成 `dist/singbox.tar.gz`，然后检查顶层目录、必要文件、POSIX 权限、LF 换行和两份 ELF 的 AArch64 标识。

如果辅助程序已经编译完成，只打包可执行：

```powershell
python tools/package.py --output dist/singbox.tar.gz
python tools/verify_package.py dist/singbox.tar.gz
```

在 Linux 上也可从 `plugin` 的上级目录执行传统命令：

```sh
./build.sh

# 或在两份 ARM64 二进制已经就绪时手工打包：
cd plugin
tar -czf ../singbox.tar.gz singbox
```

传统命令要求源文件已经是 LF 换行，并且安装脚本、后端脚本、钩子和 `bin/*` 都具有 `0755` 权限。为避免 Windows 权限和换行问题，优先使用 `tools/package.py`。

## 首次安装与安全测试

1. 先备份路由器配置，并确认其他透明代理插件均处于关闭状态。
2. 校验交付文件的 SHA-256，然后在 Koolshare 软件中心选择“离线安装”，上传 `singbox.tar.gz`。
3. 安装完成后先不要启用。确认普通上网、IPv4 和 IPv6 都与安装前一致。
4. 打开“sing-box”页面，填入订阅地址，选择“国内直连”，保持“UDP 透明代理”关闭，点击“更新订阅”。
5. 确认页面显示节点数量、选择一个节点，并确认更新/应用完成且没有“配置校验失败”。为避免凭据泄漏，核心检查器的原始诊断不会写入 WebUI 日志。
6. 打开启用开关并保存。先验证网页访问、国内站点、代理站点和 IPv6 直连。
7. TCP 模式稳定后，如确实需要游戏、QUIC 或其他 UDP 代理，再单独开启 UDP。若模块或 TPROXY 不可用，后端会降级为 UDP 直连，不应影响 TCP。
8. 重启路由器一次，验证开机恢复、WAN 重连和软件中心状态。

不要在首次验证时同时开启 AiMesh、Guest Network Pro、双 WAN、VPN Fusion、WireGuard 或 OpenVPN。本版没有为这些组合建立兼容性结论。

## 停止与卸载

正常情况直接在 WebUI 关闭插件。无法打开 WebUI 但仍能 SSH 时，可执行：

```sh
/koolshare/scripts/singbox_service.sh stop manual
```

只有在后端确认插件的 PREROUTING 跳转已经摘除后，才会停止核心。卸载也遵循同一原则：若无法安全恢复直连，卸载会中止，不会盲目删除核心或网络所有权标记。

卸载会删除程序、WebUI、钩子、规则和 DBus 设置，但保留 `/koolshare/configs/singbox` 中的节点与配置，便于审计或重装。订阅 URL 不会保留在 DBus 中。这些保留文件可能含节点凭据；确认不再需要后，可在完成卸载并核对路径后手动执行 `rm -rf /koolshare/configs/singbox`。

## 已知限制

- 已在目标实体路由器上完成安装包哈希、ARM64 二进制执行、正式 CN 规则加载、隔离回环运行和空载内存验证；尚未正式安装插件，也未完成真实代理流量、重启、WAN 重连和卸载闭环。
- 首版不支持 TUN，不代理 IPv6，不处理路由器本机流量，也不实现按客户端或按域名的 WebUI 规则编辑器。
- Clash 的代理组和规则不会原样迁移；转换器提取受支持的代理节点，路由行为由本插件的三种模式决定。
- 订阅格式在现实中存在大量非标准扩展。无法识别的节点会被拒绝并报告计数，不会用未经校验的数据替换当前配置。
- 为适应路由器资源，两个订阅原始响应合计不得超过 2 MiB，单个 URI、URI 内解码内容和结构化标量均有更低上限；超限内容会整体拒绝或跳过对应节点。

完整来源与固定版本见 [SOURCES.md](SOURCES.md)，第三方许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
交付目录还包含完整的 `sing-box-1.13.14-corresponding-source.tar.gz` 离线对应源码包，与离线包中的 GPL 核心逐字节对应。
