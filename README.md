# Drawbridge

> 白名单域名的「内网门禁」:这些域名**只能在内网/VPN 下访问**;不在内网时一律阻断,其余流量完全不碰。

吊桥隐喻:
- **在内网** → 吊桥放下 → 通行(完全透明,等同没装本工具)
- **不在内网** → 吊桥拉起 → 白名单域名阻断(快速失败)

## 一句话架构

一个 **root LaunchDaemon** + **菜单栏 App**,不碰 NetworkExtension:
用 macOS 自带 **pf** 按 IP 封锁 + **本地 DNS 代理** + **本地 SNI 透明代理** 三层拦截，
由「主动探测内网专属端点」驱动 在内网/不在内网 的状态切换。

设计优先级:**拦死不漏 ≫ 误伤 / 可用性**。

## 状态

📐 设计已定稿，见 [`docs/DESIGN.md`](docs/DESIGN.md)。
📋 实现方案(分 4 个子计划)：Plan 1 已落地，见 [`docs/superpowers/plans/2026-06-30-drawbridge-core.md`](docs/superpowers/plans/2026-06-30-drawbridge-core.md)。

子计划划分(全部已写出并执行,详见 [`STATUS.md`](STATUS.md)):
1. **DrawbridgeCore — 策略引擎**(纯逻辑)✅ 实现 + 56 测试绿
2. **Wire 解析器**(SNI / DNS 报文 + PolicyEngine)✅ 实现(含在 56 内)
3. **Root daemon**(pf + 代理 + 探测 + XPC)✅ 代码完成、`swift build` 通过;运行需 root,且 **pf 重定向 go/no-go spike 待你本机验证**([`spike/README.md`](spike/README.md))
4. **菜单栏 App** ✅ 源码写完、对 macOS 13 SDK typecheck 通过;构建需 Xcode([`app/BUILD.md`](app/BUILD.md))

`swift test` → **63 个测试通过**。本环境(仅 CLT、无 root、无 Xcode)能验证到此;其余需你本机,见 `STATUS.md`。

## 平台

macOS（个人自用，无需 App Store / 无需 Apple 审核；但若走签名分发仍需 Developer ID）。
