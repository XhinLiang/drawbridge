# Drawbridge 🌉

[![CI](https://github.com/XhinLiang/drawbridge/actions/workflows/ci.yml/badge.svg)](https://github.com/XhinLiang/drawbridge/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-blue)](#平台)
[![Swift](https://img.shields.io/badge/swift-5.9-orange)](Package.swift)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

[English](README.md) | **简体中文**

> 拦截名单(域名/IP 网段)的「内网门禁」:名单上的目标**只能在内网/VPN 下访问**;不在内网时一律阻断,其余流量完全不碰。

吊桥隐喻:

- **在内网** → 吊桥放下 → 通行(完全透明,等同没装本工具)
- **不在内网** → 吊桥拉起 → 名单上的域名/网段阻断(快速失败)

典型用途:防止不在公司内网/VPN 时误访问内部系统的公网入口、或强制某些站点只允许在受控网络环境下访问。

<p align="center">
  <img src="docs/assets/drawbridge-hero.png" alt="在内网时吊桥放下、流量正常通行;不在内网时吊桥拉起、连接被 TCP RST 拒绝" width="820">
</p>

## 一句话架构

一个 **root LaunchDaemon** + **菜单栏 App**,不碰 NetworkExtension:
daemon 通过 macOS **raw utun/TUN** 创建虚拟网卡,把拦截名单中域名解析得到的 IP 前缀(以及直接填写的静态 IP 网段)路由进 TUN,再用用户态 packet netstack 回写 TCP RST / DNS NXDOMAIN,实现 off-VPN 快速阻断。

状态切换由「主动探测内网专属端点」驱动:

- 在内网:移除 Drawbridge 添加的路由,流量不进 TUN,等同未安装。
- 不在内网:把已累积的拦截名单 IP 前缀路由进 TUN,命中的连接快速失败。

一旦布防(见下),设计优先级是:**拦死不漏 ≫ 误伤 / 可用性**。

## 布防模型:菜单栏图标 = 是否在拦截

daemon **不再开机常驻**。它由 launchd **按需拉起**:菜单栏 App 打开时才建 TUN、路由、内网探测,真正开始拦截;App 退出或崩溃时,daemon 立即清理路由、销毁 TUN 并退出,系统里不留任何 root 进程,也完全不拦截。也就是说:

- **打开 App = 已布防**(图标就是真实状态,不再是"装了但没准儿在拦截"的猜测)
- **关闭 App = 未布防**(裸奔,和没装一样)
- daemon 中途崩溃、App 还开着时会自动重连并重新布防,无需手动干预
- 默认情况下**重启电脑后不会自动布防**,需要手动打开一次 App;想要开机自动布防,可以在设置里勾选「登录时自动布防」(默认关闭)

这是刻意的取舍:用"图标所见即所得"换掉了"开机就有保护"。如果你需要持续保护,请打开「登录时自动布防」或养成开机后打开 App 的习惯。

## 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/XhinLiang/drawbridge/main/scripts/install.sh | sudo bash
```

自动下载最新的 universal(Apple Silicon + Intel)release、校验 checksum、把 `Drawbridge.app` 装进 `/Applications`、注册按需拦截 daemon、打开菜单栏 App。拦截逻辑跑在 LaunchDaemon 里,所以安装需要 root;安装完成后日常使用**不再需要 sudo**。担心 `curl | sudo bash`?[`scripts/install.sh`](scripts/install.sh) 很短,可以先审计再执行。

一键卸载:

```bash
curl -fsSL https://raw.githubusercontent.com/XhinLiang/drawbridge/main/scripts/uninstall.sh | sudo bash
```

## 从源码构建

### 1. 构建

不需要 Xcode,CLI 工具链即可:

```bash
swift test                  # 全量单测
./scripts/build-app.sh      # 产出 ad-hoc 签名的 build/Drawbridge.app(含内嵌 daemon)
```

### 2. 安装 daemon(需要 root,仅此一次)

拦截发生在 root LaunchDaemon 里,App 只是控制面。daemon 按需启动——这一步只是把它注册进 launchd,不会立即运行它:

```bash
swift build -c release --product drawbridge-daemon
sudo bash scripts/install-daemon.sh
```

卸载:`sudo bash scripts/uninstall-daemon.sh`。

### 3. 运行菜单栏 App

```bash
open build/Drawbridge.app
```

打开 App 的瞬间,launchd 按需拉起 daemon 并开始布防(不需要额外的 `sudo`/`launchctl kickstart`)。菜单栏出现锁形图标(🔒 拦截中 / 🔓 放行 / ⚠️ 正在连接或已断开),点开是原生菜单:

- **状态行**:布防连接状态、在内网/不在内网、已封网段数、captive portal 提示、暂停状态
- **暂停 10 分钟 / 恢复拦截**:临时放行(如连酒店 Wi-Fi 登录页)
- **编辑拦截列表 / 探测端点…(⌘,)**:打开设置窗口
- **退出 Drawbridge(⌘Q)**:立即停止拦截,daemon 清理后退出

### 4. 配置

设置窗口(System Settings 风格)有两个页签:

- **配置**:
  - `登录时自动布防`:开启后登录会自动打开 Drawbridge 并布防;默认关闭(见上面「布防模型」)
  - `需拦截域名 / 网段`:每行一条,支持两种写法——
    - 域名后缀,如 `internal.example.com`(域名解析出的 IP 前缀按 /24 累积)
    - 静态 IP/网段,如 `110.242.68.0/24`;裸 IP(`1.2.3.4`)按 /32 精确拦截,不走 DNS
  - `内网探测端点`:每行一个 `IP:port`,必须是**只有内网可达**的稳定端点,用于判定当前是否在内网
  - 校验不通过会内联报错并禁用保存;保存(⌘S)后 daemon 立即热应用新配置
- **拦截日志**:最近被 RST 掉的连接记录

也可以直接编辑 `/Library/Application Support/Drawbridge/config.json`(daemon 重启后生效);App 内保存走 XPC,无需重启。历史原因,JSON 里的拦截名单 key 仍叫 `whitelist`。

## 平台

macOS 13+。个人自用路径只需要 root/sudo,不需要 App Store、Apple 审核、NetworkExtension entitlement 或 Developer ID。若要用 `SMAppService` 做更好的安装体验,仍需要合适的代码签名。

## 开发

```bash
swift test                          # 单测 + 集成测试(无需 root)
sudo bash spike/run-tun-spike.sh    # live GO/NO-GO:utun 能否捕获本机流量
sudo bash scripts/finish-tun.sh     # live 端到端验收
```

- [docs/DESIGN.md](docs/DESIGN.md) — 当前设计文档
- [docs/adr/](docs/adr/) — 为什么放弃 pf `rdr` 转向 raw utun

## License

[MIT](LICENSE)
