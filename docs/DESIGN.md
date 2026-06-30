# Drawbridge — 设计共识

> 本文档是 grill-me 拷问过程沉淀下来的设计决策，作为后续写实现方案的依据。
> 优先级贯穿全文:**拦死不漏(no leak)≫ 误伤(false positive)/ 可用性**。

## 1. 目标

针对一组**白名单域名**(后缀匹配),做「内网门禁」:

- **在内网**(VPN / 办公网) → 跟没装本工具**完全一致**(透明放行)。
- **不在内网** → 白名单域名**无条件阻断**,快速失败(立即 RST,不等超时)。
- **非白名单流量** → 永远不碰。

注意:这些白名单域名**公网本来也能解析、能连**。本工具是**策略强制**(确保只能走 VPN 访问),不是为了解决"内网域名 off-VPN 解析慢"的延迟问题。

## 2. 威胁/鲁棒性档位

要挡住的绕过方式(用户明确要求):

- ✅ 走系统解析器的正常 app
- ✅ **Chrome/Firefox 自带 DoH**(域名加密)
- ✅ **直连 IP / 缓存 IP / 写死 IP**

→ 结论:**必须在连接层拦截**,纯 DNS 拦截不够。

## 3. 架构:pf + root daemon(不用 NetworkExtension)

**关键判断:不需要 TUN,也不需要 NetworkExtension。**

- 核心逻辑是纯粹的「按目标 放行/阻断」。
- NetworkExtension(content filter / TUN)即便自用,也要 付费 Developer 账号 + Developer ID 签名 + entitlement(content-filter 还要 Apple 单独授权)+ 系统批准,ceremony 重。
- 既然按 IP/CIDR 拦,macOS 自带 **pf** 正好够用,零 entitlement / 零 Apple 审批 / 零 System Extension。

### 组件

| 组件 | 角色 |
|---|---|
| 菜单栏 App(per-user) | 显示内网状态 / 拦截开关、看拦截日志、编辑配置、临时暂停 |
| **root LaunchDaemon**(SMAppService 注册, KeepAlive) | 核心,含下面子模块 |
| · 内网探测器 | TCP-connect 一组内网专属 `IP:port`,~1s 超时,5–10s + 网络变化时探,非对称迟滞 |
| · 本地 DNS 代理 | **pf rdr 53 到它**(不碰系统 DNS 配置);off-VPN 对白名单域名回 NXDOMAIN;其余按**原始目的**(=真实上游,自动含 VPN split-DNS)透明转发;学到的 IP 喂累积表 |
| · 本地 SNI 透明代理 | pf 把 443 rdr 给它,读 TLS ClientHello 的 SNI |
| · pf 控制器 | 维护累积 CDN IP/前缀表(v4+v6);下规则、`pfctl -k` 杀状态 |

App ↔ daemon 通过 **XPC** 通信。

## 4. 状态机(由内网探测驱动)

```
[在内网]   pf 清空、DNS 正常转发、不拦任何东西  ──  等同未安装
   ▲  │  探测连续成功 N 次 ↑       探测失败 → 立即切换 ↓ (并 pfctl -k 杀现存连接)
   │  ▼
[不在内网] 三层拦截全开
```

**非对称迟滞**:探测失败 → **立刻**切封锁(不留泄漏窗口);要连续成功 N 次才解封。

## 5. 不在内网时的三层拦截(数据流)

1. **DNS 层**(通过 **pf rdr 出站 53 → 本地 DNS 代理** 接管,不改系统 DNS 配置):
   白名单域名解析 → `NXDOMAIN`(走系统解析器的 app 当场失败)。
   顺带 strip HTTPS/SVCB 记录里的 ECH key,逼系统解析器路径回落明文 SNI(DoH 客户端管不到)。
   其余域名按 pf `DIOCNATLOOK` 读出的**原始目的**透明转发(自动适配 VPN split-DNS),并把解析结果喂给 IP 累积表。
2. **pf 层**:
   - 所有出站 **TCP 443(v4+v6)→ rdr 到 SNI 代理**。
   - 累积 CDN IP 表里的 IP **全端口 `block return`**(回 RST,快速失败)。
   - **block 所有出站 UDP 443(QUIC)** → 逼客户端回落 TCP 443 → 进 SNI 代理。
3. **SNI 代理**(接管所有 443):
   - SNI 命中白名单后缀 → **drop**。
   - SNI 可读但不命中 → 透明中转到原始目的(pf `DIOCNATLOOK` 取原 dst)。
   - **SNI 读不到(ECH)→ drop**(严格档:off-VPN 时所有 ECH 443 一律断)。

### 在内网时

pf 清空、DNS 正常转发、SNI 代理不介入 → **与非 TUN 完全一致**。

## 6. 关键决策清单(已拍板)

| 维度 | 决策 |
|---|---|
| 拦截层级 | 连接层(DNS + SNI + IP 三层) |
| CIDR 来源 | IP 累积(观测到的 IP + 前缀);**SNI 为主力,IP 表为非-TLS/ECH 兜底** |
| 漏/误伤取舍 | **拦死不漏**,接受误伤 |
| 所有 443 | off-VPN 时全部过 SNI 代理(不只已知 IP) |
| ECH(看不到 SNI) | **一律 drop**(严格) |
| QUIC / UDP 443 | off-VPN 时 block,逼回落 TCP |
| IPv6 | v4 + v6 同机制都封 |
| 域名匹配 | **后缀匹配**,按点边界(corp.com 命中 *.corp.com,不误中 evilcorp.com) |
| 内网判定 | 主动 TCP-connect 一组内网专属 `IP:port`,**任一通即在内网**;fail-closed;非对称迟滞 |
| 切换时现存连接 | 切到 off-VPN 时 `pfctl -k` **立即杀掉** |
| 崩溃容错 | KeepAlive 快速重启;**daemon 启动时总是把 pf anchor 重置为当前正确状态**。崩溃窗口(~1s)内被 rdr 的 53/443 流量**短暂中断**(是中断不是泄漏,方向安全),重启即恢复。pf anchor 的有效性绑定 daemon 存活 |
| captive portal | **自动检测 + 通知 + 一键手动暂停**;系统绝不自动放松拦截(无自动泄漏) |
| 安装/特权 | **SMAppService.daemon**(macOS 13+),用户在「系统设置→登录项」开关批准;App 需签名(Developer ID 或自签后手动信任) |
| App↔daemon | **XPC**(Mach service)+ daemon 用 audit token 校验客户端签名,只认本 App |
| 可观测性 | 菜单栏状态 + 拦截日志(哪个域名/IP、哪一层、为什么)+ 手动暂停 |

## 7. 配置(可热重载)

| 配置项 | 形态 | 说明 |
|---|---|---|
| 白名单域名 | 后缀列表 | 空 → 退化成"不干活"(安全) |
| 内网探测端点 | **一组** `IP:port` | 任一通=在内网;全配错/全不通 → 一直全封,UI 必须明确告警 |
| 存储 | root 拥有的 `config.json` | 仅 daemon 可写 |
| 编辑 | 菜单栏 App → **XPC** → daemon 校验 + 落盘 + 热重载 | 特权 helper 是唯一写入者/校验者 |

校验 / fail 行为:
- 白名单为空 → 不拦(安全方向)。
- 探测端点缺失/非法 → 判定不了 → fail-closed → **白名单域名永远被封**,UI 报"探测端点没配/连不上,正处于全封状态"。

## 8. 诚实的残留漏点(即使全选严格仍存在)

1. **全新 IP + DoH + 非 443 端口**(内部服务跑在 8443/自定义端口):SNI 代理只管 443,这类连接只能靠 IP 累积表,新 IP 学到前会漏。
2. **明文 HTTP/80 到全新 IP + DoH**:Host 头在 80,SNI 代理默认不看 80(除非也 rdr 80 读 Host)。
3. **DoH 解析过程本身**加密看不到;只能靠后续连接落到 443/IP 层兜回来。

常见浏览 / HTTPS 场景已被堵死;以上是"全新 IP 首连 + 不走 443/TLS"的窄缝,属后续可加固项。

## 9. 实现细节(已拍板)

1. **DNS 接管 / 上游**:`pf rdr` 出站 53 → 本地 DNS 代理,代理读**原始目的**透明转发(自动含 VPN split-DNS)。**不碰系统 DNS 配置**。
2. **captive portal**:自动检测疑似未登录门户 → 弹通知 + 一键手动暂停;不自动放行。
3. **IP 累积器**:
   - 前缀粒度 **/24**(IPv6 用 **/64**)。
   - 刷新 **事件驱动 + 周期兜底**:DNS 代理实时学到的解析结果立即入表;另启动时 / 网络变化时 / 每 ~10min 主动解析白名单域名补充。
   - 角色已缩小:443 主路由 SNI 代理负责,IP 表只兜底**非-443 端口 / 非-TLS** 流量。
4. **安装/特权**:`SMAppService.daemon`(macOS 13+),用户在「登录项」批准;App 签名(Developer ID / 自签手动信任)。
5. **App↔daemon**:`XPC` Mach service,daemon 用 audit token 校验客户端签名。
   - 接口草案:`getStatus`、`getConfig`、`setConfig`(校验+热重载,返回校验结果)、`pause(duration)` / `resume`、`getRecentBlocks` / 日志推送、`forceRefreshIPTable`。

## 10. 你需要提供的输入(运行前)

- 白名单域名清单(后缀)。
- 一组内网专属探测端点 `IP:port`(公网连不上、VPN/办公网能通、稳定)。
