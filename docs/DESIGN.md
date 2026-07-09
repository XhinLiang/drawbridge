# Drawbridge — 当前设计

> **关联 MR**:
> - 不适用

## TL;DR

- Drawbridge 是一个 macOS 内网门禁工具:在内网/VPN 时不改写流量,离开内网时阻断白名单域名对应的访问。
- 当前实现使用 root LaunchDaemon 创建 raw utun/TUN,将白名单域名解析得到的 IP 前缀路由进 TUN,并在 packet 层返回 TCP RST 或 DNS NXDOMAIN。
- 早期 pf `rdr` + DNS/SNI 透明代理方案已经废弃,原因是 macOS pf 不能捕获本机发起的连接。
- 当前验证范围是 IP 层阻断。SNI 精确识别和 shared-IP/CDN 首连覆盖是后续增强项。

## 目录

- [目标](#目标)
- [当前架构](#当前架构)
- [状态机](#状态机)
- [阻断路径](#阻断路径)
- [配置](#配置)
- [已验证行为](#已验证行为)
- [限制与后续增强](#限制与后续增强)
- [历史决策](#历史决策)

## 目标

Drawbridge 针对一组白名单域名后缀提供本机侧访问约束:

- 在内网或 VPN 内:移除 Drawbridge 添加的路由,目标流量不进入 TUN,行为等同未安装。
- 不在内网或 VPN 内:阻断白名单域名对应的已知 IP 前缀,连接快速失败。
- 非白名单流量:不主动路由进 TUN,由系统正常处理。

这些白名单域名可能在公网也能解析或连接。Drawbridge 的目标是策略强制,
不是 DNS 加速或 VPN 替代品。一旦布防,设计优先级仍然是 **拦死不漏 > 误伤 / 可用性**。

## 当前架构

当前实现由一个 root LaunchDaemon 和一个菜单栏 App 组成。root daemon 持有
TUN、路由、探测和策略状态;App 通过 XPC 读取状态、修改配置、暂停或恢复阻断。

**daemon 按需启动、跟随 App 会话存活**(2026-07-09 起,详见
`docs/superpowers/specs/2026-07-09-app-driven-on-demand-blocking-design.md`):
LaunchDaemon plist 不再设置 `RunAtLoad`/`KeepAlive`,launchd 只在 App 建立
XPC 会话连接时按需拉起 daemon;`DaemonController.startListening()` 仅发布
XPC 服务,真正的 TUN/路由/探测由 `sessionOpened()`/`sessionClosed()`(由
`XPCService` 的连接 accept/invalidate 回调驱动)触发的
`beginEnforcingLocked()`/`endEnforcingLocked()` 负责;会话断开(App 退出或
崩溃)后 daemon 清理并 `exit(0)`,进程不常驻。**这意味着"布防"与"App 是否
打开"完全绑定**:App 打开即已布防、图标可信;App 关闭则未布防、无 root 进程
残留;重启电脑后默认不会自动布防,除非在设置里打开"登录时自动布防"
(`SMAppService.mainApp` 登录项,默认关闭)。这是有意识地牺牲"开机即保护",
换取"图标所见即所得"。

```mermaid
graph TB
    App["Drawbridge.app"]
    XPC["XPC service"]
    Daemon["drawbridge-daemon"]
    Config["config.json"]
    Prober["IntranetProber"]
    Accumulator["IPAccumulator"]
    Routes["RouteController"]
    Tun["raw utun"]
    Engine["TunEngine"]
    Netstack["Netstack packet responses"]

    App --> XPC
    XPC --> Daemon
    Daemon --> Config
    Daemon --> Prober
    Daemon --> Accumulator
    Daemon --> Routes
    Routes --> Tun
    Tun --> Engine
    Engine --> Netstack
    Accumulator --> Routes
```

核心模块职责:

| 模块 | 职责 |
|---|---|
| `DaemonController` | 维护 blocking 状态,协调 TUN、路由、探测、IP 累积和 XPC |
| `TunDevice` | 通过 `PF_SYSTEM` / `com.apple.net.utun_control` 创建 raw utun |
| `RouteController` | 将当前需要阻断的 CIDR 加到 utun 路由,并移除过期路由 |
| `TunEngine` | 读取进入 utun 的 IP 包,按状态返回 RST 或 NXDOMAIN |
| `IPAccumulator` | 周期解析白名单域名,维护已知 IP 前缀集合 |
| `IntranetProber` | TCP connect 内网专属 `IP:port`,驱动 on/off intranet 状态 |
| `XPCService` | 为 App 暴露 status/config/pause/resume/refresh 接口 |

## 状态机

内网状态由探测端点驱动。失败方向 fail-closed,成功方向需要连续成功达到阈值。

```mermaid
stateDiagram-v2
    [*] --> OffIntranet: 默认
    OffIntranet --> OnIntranet: 连续成功达到 successThreshold
    OnIntranet --> OffIntranet: 任一轮探测失败
    OffIntranet --> Paused: 用户暂停
    Paused --> OffIntranet: 暂停到期或手动恢复
    OnIntranet --> Paused: 用户暂停
    Paused --> OnIntranet: 恢复后探测为内网
```

状态含义:

| 状态 | 行为 |
|---|---|
| `onIntranet` | `RouteController.route([])`,移除 Drawbridge 路由 |
| `offIntranet` | 将已累积 CIDR 路由进 utun,`TunEngine` 阻断命中流量 |
| `paused` | 暂停期间移除路由,不自动放宽 captive portal |

## 阻断路径

off-intranet 且未暂停时,daemon 根据 `IPAccumulator.currentCIDRs` 更新路由。
进入 utun 的流量由 `TunEngine.response` 处理:

1. IPv4 UDP/53 DNS 查询命中白名单后缀时,构造 NXDOMAIN 响应。
2. IPv4 TCP SYN 进入已路由前缀时,构造 RST+ACK 响应,让连接快速失败。
3. 其他包不转发。由于这些包已经被路由进 utun,不会继续走系统默认路径。

该模型的关键点是"只把需要阻断的前缀路由进 TUN"。因此非白名单流量通常不会
进入 Drawbridge,也不需要透明代理转发。

## 配置

配置文件位于:

```text
/Library/Application Support/Drawbridge/config.json
```

主要字段:

| 字段 | 说明 |
|---|---|
| `whitelist` | 要保护的域名后缀列表 |
| `probeEndpoints` | 内网专属探测端点,格式为 IP literal + port |
| `probeIntervalSeconds` | 探测周期 |
| `probeTimeoutMillis` | 单个 TCP connect 超时 |
| `successThreshold` | 从 off-intranet 回到 on-intranet 所需连续成功次数 |
| `ipRefreshSeconds` | 白名单域名周期解析间隔 |

空白名单意味着没有可路由的阻断目标。探测端点为空或不可达时,状态保持
off-intranet,但只有已累积的白名单 CIDR 会被实际路由并阻断。

## 已验证行为

`docs/acceptance-log.md` 记录了目标机器上的 live acceptance:

- `spike/run-tun-spike.sh` 验证 raw utun 能捕获本机发起、被路由进 utun 的流量。
- `scripts/finish-tun.sh` 验证白名单域名对应 IP 被阻断,control domain 正常访问。
- `swift test` 覆盖 core parser、policy、packet response、daemon 组件等逻辑。

## 限制与后续增强

当前实现是 IP 层阻断,不是完整透明代理:

- shared-IP/CDN 场景可能误伤同 IP 上的非白名单服务。
- 新 IP 在被 `IPAccumulator` 解析并路由前存在首连窗口。
- SNI 精确识别尚未接入 TUN relay netstack。
- IPv4 packet response 是当前主要验证路径;IPv6 需要进一步补齐和验收。
- `XPCService` 的 DEBUG 签名校验仍偏宽松,真实分发前需要补齐 `SecCode` audit-token 校验。

后续如需更严格的域名级精度,应在 TUN 上接入 relay netstack:终止或代理 TCP
握手,读取 ClientHello SNI,并按 `PolicyEngine.tlsVerdict` 决策 drop/relay。

## 历史决策

早期设计选择了 macOS pf `rdr` + 本地 DNS/SNI 透明代理,因为它理论上可以避免
NetworkExtension 的签名和 entitlement 成本。root spike 证明该前提不成立:
macOS pf `rdr` 没有捕获本机发起的连接。

相关记录:

- `docs/adr/0001-pf-local-redirect-loop-prevention.md`:pf local redirect NO-GO 及 loop-prevention 历史。
- `docs/adr/0002-tun-interception-pivot.md`:接受 raw utun/TUN 作为当前拦截原语。
- `spike/README.md`:当前 TUN spike 与历史 pf spike 的运行说明。
