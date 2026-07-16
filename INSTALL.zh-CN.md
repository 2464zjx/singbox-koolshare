# singbox 0.1.1 安装与验收说明

## 先确认适用范围

本测试版只允许安装到下面这套环境：

- 路由器：ASUS `RT-AX86U_PRO`
- 固件：ASUSWRT-Merlin `3006.102.7_2`
- 内核与架构：`4.19.183`、`aarch64`
- Koolshare/rogsoft 软件中心：`1.9.56`
- `/koolshare` 实际指向 `/jffs/.koolshare`，`/jffs` 为 ext4

安装器会再次检查这些条件，任何一项不符都会在写入插件文件前退出。这个插件是非官方社区项目，与 ASUS、Koolshare、sing-box/SagerNet 均无隶属或背书关系。

本版只接管主 LAN 客户端转发的 IPv4。它不代理 IPv6、不接管路由器自身的 `OUTPUT`、不改 DNS/dnsmasq、不改 NVRAM、不改系统默认路由，也不使用 TUN。TCP 使用 REDIRECT；UDP TPROXY 默认关闭。

## 安装前

`0.1.0` 在目标固件上存在卸载前状态处理兼容问题：目标机的 DBus 位于 `/usr/bin/dbus`，但该版本在卸载前半段直接检查 `/koolshare/bin/dbus`。这不影响安装和正常代理运行，但在卸载中止时无法可靠保存、禁用和恢复插件状态或定时更新。不要新装 `0.1.0`；若已经安装，应先离线上传完整 `0.1.1` 包完成升级，再卸载。

1. 在路由器管理页备份当前配置，并确保可以通过网线和 SSH 管理路由器。
2. 关闭 fancyss、MerlinClash、KoolProxy 及其他透明代理插件。
3. 首次测试期间不要启用 AiMesh、Guest Network Pro、双 WAN、VPN Fusion、WireGuard 或 OpenVPN。
4. 对照交付目录中的 `SHA256SUMS.txt` 校验 `singbox.tar.gz`。不要把源码包或对应源码包上传到软件中心。

## 离线安装

1. 进入 Koolshare 软件中心的“离线安装”。
2. 只选择并上传 `singbox.tar.gz`。
3. 等待页面明确显示安装完成，再刷新软件中心。
4. 打开“sing-box”页面。首次安装后插件应当是关闭状态；此时核心、iptables 规则和策略路由都不应运行。
5. 在尚未启用插件时，先确认原有 IPv4、IPv6 和 DNS 上网均正常。

## 首次配置

1. 填入一个或两个订阅地址，点击“更新订阅”。订阅 URL 会保存在 Koolshare DBus 中，普通插件页面不会回显，但路由器 root 或主动查询相应 API 的已登录管理员仍可读取；它不是加密保险库。
2. 确认页面显示节点，选择一个节点。每次最多保留 256 个节点。
3. 模式先用“中国大陆直连，其余代理”。也可以选择“完全直连”，该模式是真正旁路：不会启动核心，也不会挂接规则。
4. 保持“UDP 透明代理”关闭。先只验证 TCP，确认稳定且确有需要时再尝试 UDP。
5. 保存配置；确认没有“配置校验失败”。插件会先用 `sing-box check` 检查候选配置，成功后才提交。
6. 打开启用开关并保存。依次验证普通网页、国内站点、需要代理的站点、原有 DNS 行为和 IPv6 直连。
7. 最后重启路由器一次，检查开机恢复；再观察一次 WAN 重连后的状态。

## 查看状态和日志

WebUI 会显示核心、透明代理和健康状态。SSH 下可只读查看：

```sh
/koolshare/scripts/singbox_service.sh status
tail -n 100 /tmp/upload/singbox_log.txt
tail -n 100 /tmp/upload/singbox_core.log
```

订阅凭据不会写入管理日志；核心原始配置检查诊断也不会写入 WebUI 日志。

如果健康状态显示 `recovery-required`，表示上一次应用被中断或无法确认核心属于旧配置还是新配置。插件会阻止开机、WAN 或防火墙事件自动重新挂接透明代理规则。先确认页面中的模式、节点和 UDP 选择正确，再点击一次保存；若只想恢复原生网络，则关闭启用开关并保存。不要手工添加或删除它的 iptables 规则。

## 紧急恢复直连

优先在 WebUI 关闭插件。若 WebUI 无法使用但 SSH 正常，执行：

```sh
dbus set singbox_enable=0
/koolshare/scripts/singbox_service.sh stop emergency
/koolshare/scripts/singbox_service.sh status
```

只有状态确认专用 PREROUTING 跳转已经摘除后，后端才停止核心；若无法确认，它会保留核心监听，避免把流量送到无人监听的端口。不要执行 `iptables -F`，不要清空 ASUSWRT 系统链，也不要手工删除运行目录或核心。

如果安装被中断且后端脚本缺失，请重新上传同一份完整 `singbox.tar.gz`，安装完成后再关闭或卸载，不要靠删除零散文件处理。

## 卸载和凭据清理

先在 WebUI 关闭插件，再从 Koolshare 软件中心卸载。卸载器会先恢复直连；如果无法安全摘除自有规则，它会中止卸载而不是盲目删文件。

程序、WebUI、事件钩子、订阅 URL 和插件 DBus 设置会被删除。`/koolshare/configs/singbox` 会特意保留，里面可能含节点和配置凭据。确认插件已经完全卸载且不再需要审计或重装数据后，才可手动执行：

```sh
rm -rf /koolshare/configs/singbox
```

## 当前限制

- 这是 `0.1.1` 设备限定测试版；已在目标路由器上验证安装包、ARM64 核心启动、CN 规则加载和空载内存，但尚未正式安装插件，也没有替代真实代理流量、重启和卸载验收。
- 不支持 TUN、IPv6 代理、路由器本机流量代理、按客户端分流或自定义域名规则。
- Clash 订阅只提取受支持节点，不迁移代理组和原始 Clash 规则。
- 现实中的订阅扩展很多；无法安全识别的节点会被丢弃并计数，旧的可用配置不会被未经检查的数据直接覆盖。

完整测试范围和已知未验证项见 `TESTING.md`。
