# Drawbridge

> 拦截名单(域名/IP 网段)的「内网门禁」:名单上的目标**只能在内网/VPN 下访问**;不在内网时一律阻断,其余流量完全不碰。

吊桥隐喻:
- **在内网** → 吊桥放下 → 通行(完全透明,等同没装本工具)
- **不在内网** → 吊桥拉起 → 名单上的域名/网段阻断(快速失败)

典型用途:防止不在公司内网/VPN 时误访问内部系统的公网入口、或强制某些站点只允许在受控网络环境下访问。

## 一句话架构

一个 **root LaunchDaemon** + **菜单栏 App**,不碰 NetworkExtension:
daemon 通过 macOS **raw utun/TUN** 创建虚拟网卡,把拦截名单中域名解析得到的 IP 前缀(以及直接填写的静态 IP 网段)路由进 TUN,再用用户态 packet netstack 回写 TCP RST / DNS NXDOMAIN,实现 off-VPN 快速阻断。

状态切换由「主动探测内网专属端点」驱动:
- 在内网:移除 Drawbridge 添加的路由,流量不进 TUN,等同未安装。
- 不在内网:把已累积的拦截名单 IP 前缀路由进 TUN,命中的连接快速失败。

设计优先级:**拦死不漏 ≫ 误伤 / 可用性**。

## 如何使用

### 1. 构建

不需要 Xcode,CLI 工具链即可:

```bash
swift test                  # 全量单测
./scripts/build-app.sh      # 产出 ad-hoc 签名的 build/Drawbridge.app(含内嵌 daemon)
```

### 2. 安装 daemon(需要 root)

拦截发生在 root LaunchDaemon 里,App 只是控制面:

```bash
swift build -c release --product drawbridge-daemon
sudo bash scripts/install-daemon.sh
sudo launchctl kickstart -k system/io.drawbridge.daemon
```

卸载:`sudo bash scripts/uninstall-daemon.sh`。

### 3. 运行菜单栏 App

```bash
open build/Drawbridge.app
```

菜单栏出现锁形图标(🔒 拦截中 / 🔓 放行),点开是原生菜单:

- **状态行**:在内网/不在内网、已封网段数、captive portal 提示、暂停状态
- **暂停 10 分钟 / 恢复拦截**:临时放行(如连酒店 Wi-Fi 登录页)
- **编辑拦截列表 / 探测端点…(⌘,)**:打开设置窗口
- **退出 Drawbridge(⌘Q)**

### 4. 配置

设置窗口(System Settings 风格)有两个页签:

- **配置**:
  - `需拦截域名 / 网段`:每行一条,支持两种写法——
    - 域名后缀,如 `internal.example.com`(域名解析出的 IP 前缀按 /24 累积)
    - 静态 IP/网段,如 `110.242.68.0/24`;裸 IP(`1.2.3.4`)按 /32 精确拦截,不走 DNS
  - `内网探测端点`:每行一个 `IP:port`,必须是**只有内网可达**的稳定端点,用于判定当前是否在内网
  - 校验不通过会内联报错并禁用保存;保存(⌘S)后 daemon 立即热应用新配置
- **拦截日志**:最近被 RST 掉的连接记录

也可以直接编辑 `/Library/Application Support/Drawbridge/config.json`(daemon 重启后生效);App 内保存走 XPC,无需重启。历史原因,JSON 里的拦截名单 key 仍叫 `whitelist`。

## 状态

当前实现已从早期 pf 透明代理方案 pivot 到 TUN 方案。原因是 macOS pf `rdr` 不能捕获本机发起的连接,见 [`docs/adr/0001-pf-local-redirect-loop-prevention.md`](docs/adr/0001-pf-local-redirect-loop-prevention.md) 和 [`docs/adr/0002-tun-interception-pivot.md`](docs/adr/0002-tun-interception-pivot.md)。

已落地能力:
- `DrawbridgeCore`:配置校验、域名后缀匹配、内网状态机、DNS/SNI/IP/TCP/UDP 解析、packet response 构造。
- `drawbridge-daemon`:root LaunchDaemon、raw utun、路由管理、IP 累积、TCP RST/DNS NXDOMAIN 阻断、内网探测、XPC、captive portal 标记、配置热应用。
- `Drawbridge.app`:原生菜单栏状态与操作、System Settings 风格配置窗口、拦截日志、暂停/恢复。
- live acceptance:raw utun 捕获本机流量并阻断白名单 IP,control domain 正常访问,见 [`docs/acceptance-log.md`](docs/acceptance-log.md)。

已知边界:未接 SNI 精度中继,共享 IP/CDN 场景与新 IP 首次访问依赖 IP 累积;IPv6 未做 RST/NXDOMAIN 回写。详见 [`STATUS.md`](STATUS.md)。

## 平台

macOS 13+。个人自用路径只需要 root/sudo,不需要 App Store、Apple 审核、NetworkExtension entitlement 或 Developer ID。若要用 `SMAppService` 做更好的安装体验,仍需要合适的代码签名。
