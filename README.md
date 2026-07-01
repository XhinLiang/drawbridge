# Drawbridge

> 白名单域名的「内网门禁」:这些域名**只能在内网/VPN 下访问**;不在内网时一律阻断,其余流量完全不碰。

吊桥隐喻:
- **在内网** → 吊桥放下 → 通行(完全透明,等同没装本工具)
- **不在内网** → 吊桥拉起 → 白名单域名阻断(快速失败)

## 一句话架构

一个 **root LaunchDaemon** + **菜单栏 App**,不碰 NetworkExtension:
daemon 通过 macOS **raw utun/TUN** 创建虚拟网卡,把白名单域名解析得到的 IP 前缀路由进 TUN,再用用户态 packet netstack 回写 TCP RST / DNS NXDOMAIN,实现 off-VPN 快速阻断。

状态切换由「主动探测内网专属端点」驱动:
- 在内网:移除 Drawbridge 添加的路由,流量不进 TUN,等同未安装。
- 不在内网:把已累积的白名单 IP 前缀路由进 TUN,命中的连接快速失败。

设计优先级:**拦死不漏 ≫ 误伤 / 可用性**。

## 状态

当前实现已从早期 pf 透明代理方案 pivot 到 TUN 方案。原因是 macOS pf `rdr` 不能捕获本机发起的连接,见 [`docs/adr/0001-pf-local-redirect-loop-prevention.md`](docs/adr/0001-pf-local-redirect-loop-prevention.md) 和 [`docs/adr/0002-tun-interception-pivot.md`](docs/adr/0002-tun-interception-pivot.md)。

已落地能力:
- `DrawbridgeCore`:配置校验、域名后缀匹配、内网状态机、DNS/SNI/IP/TCP/UDP 解析、packet response 构造。
- `drawbridge-daemon`:root LaunchDaemon、raw utun、路由管理、IP 累积、TCP RST/DNS NXDOMAIN 阻断、内网探测、XPC、captive portal 标记。
- `Drawbridge.app`:菜单栏状态、配置编辑、拦截日志、暂停/恢复。
- live acceptance:raw utun 捕获本机流量并阻断白名单 IP,control domain 正常访问,见 [`docs/acceptance-log.md`](docs/acceptance-log.md)。

运行和验证入口见 [`STATUS.md`](STATUS.md)。

## 平台

macOS 13+。个人自用路径只需要 root/sudo,不需要 App Store、Apple 审核、NetworkExtension entitlement 或 Developer ID。若要用 `SMAppService` 做更好的安装体验,仍需要合适的代码签名。
