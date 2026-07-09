# 设计:App 驱动的按需拦截(菜单栏图标与拦截行为同步)

- 日期:2026-07-09
- 状态:已评审待实现
- 范围:daemon 生命周期 + App 会话连接 + 安装脚本/plist + 文档;`DrawbridgeCore` 纯逻辑不改

## TL;DR

把「拦截是否生效」和「菜单栏 App 是否打开」变成同一件事:**App 打开 ⟺ 已布防(armed)**。
root daemon 不再开机常驻,而是在 App 打开时由 launchd **按需拉起**,只在 App 持有的那条会话连接存活期间拦截;App 退出或崩溃 → daemon 清理路由、销毁 utun、退出,系统回到零 root 进程、零拦截。安装时一次性 `sudo` 保留(创建 utun / 改路由必须 root),之后再不需要 `sudo`。额外提供一个默认关闭的「登录时自动布防」开关。

这是对项目原有 **fail-closed ≫ 可用性** 优先级的一次**有意反转**:换取「所见即所得」的可信图标,代价是 App 关闭 / 重启未开 App 时不设防。此权衡由用户明确选择。

## 背景与现状

当前架构(见 `CLAUDE.md`、`docs/DESIGN.md`):

- **root LaunchDaemon**(`drawbridge-daemon`)开机自启(plist `RunAtLoad=true` + `KeepAlive=true`),`main.swift` → `DaemonController` 立即开始拦截并永久运行:创建 utun(`TunDevice`)、按需把待拦截 CIDR 路由进 utun(`RouteController`)、跑 intranet 探测状态机、回 RST/NXDOMAIN。
- **菜单栏 App**(`app/Drawbridge/`,`LSUIElement=true`)只是控制面,通过 XPC 读状态 / 改配置 / 暂停恢复。`XPCClient` 目前**每次调用新建一条连接、回调后即 `invalidate`**,不持有长连接。
- App **未注册任何登录项 / 自启**,安装脚本只在装完 `open` 一次。

**问题**:拦截由 daemon 独立完成,与 App 是否打开无关。重启后拦截照常生效,但菜单栏图标不会自动出现;菜单栏图标因此**不是**「当前是否在拦截」的可信指示。用户要求二者同步。

## 目标 / 非目标

**目标**

1. App 打开 ⟺ 已布防;App 关闭 ⟺ 不拦截、无 root 进程残留。
2. 菜单栏图标真实反映 daemon 实际状态(含布防中 / on-intranet 放行 / off-intranet 拦截 / 暂停 / 正在连接等)。
3. 安装后日常使用零 `sudo`。
4. 崩溃(App 或 daemon)不留下悬挂路由或 utun;daemon 崩溃在 App 仍打开时自愈。
5. 提供可选「登录时自动布防」(默认关闭)。

**非目标**

- 不改 `DrawbridgeCore` 的包处理 / 策略 / 状态机逻辑。
- 不引入 NetworkExtension / SMAppService daemon 注册(ad-hoc 签名不支持,项目定位为个人自用)。
- 不改进 SNI 精度 / IPv6 等既有 future work。

## 关键决策(用户已确认)

| # | 决策 | 取舍 |
|---|------|------|
| D1 | **App 作总开关**:打开才拦截,关闭即停 | 图标与拦截天然一致;牺牲 fail-closed(重启未开 App 不设防) |
| D2 | **daemon 按需启动、退出即退**:不开机自启,App 连接时 launchd 按需拉起,会话断开即清理退出 | App 关闭时无 root 进程;代价是崩溃需清理、按需拉起有小启动延迟 |
| D3 | **可选「登录时自动布防」**,默认关闭 | 想要常态保护者可开;开启后等价于「登录后自动布防」,仍有登录→App 启动的短窗口 |

## 架构设计

### 1. daemon 生命周期

`LaunchDaemon` plist(`io.drawbridge.daemon.plist`)改为**按需**:

- **去掉** `RunAtLoad`;**去掉**常驻 `KeepAlive`(改为不设或设为按需语义)。
- **保留** `MachServices`(`io.drawbridge.daemon.xpc`)——这条广告让 launchd 在有客户端连接该 Mach 服务时**按需启动** daemon(以 plist 指定的 root 身份运行);非 root 的 App 有权触发这次启动。
- 安装时仍需 `sudo` 把 plist bootstrap 进 system 域(仅注册 Mach 服务,`RunAtLoad=false` 时**不会**真的启动 daemon),安装脚本**不再 kickstart**。

daemon 进程内的状态拆成两段(需重构 `DaemonController` 与 `main.swift`):

- **listen-only(默认)**:启动后先跑**启动清理扫除**(见 §3),再只监听 XPC,**不**建 utun / 不改路由 / 不探测。
- **enforcing**:收到**已授权会话**(见 §2)后才 `startEnforcement()`——建 utun、`RouteController.bringUp()`、启动 prober + 状态机;会话断开时 `stopEnforcement()` 清理并 `exit(0)`。
- **idle-exit 守卫**:被拉起后若 N 秒(如 5s)内没有等到已授权会话(例如某进程只是戳了一下 Mach 服务),清理并退出,避免残留一个空转 daemon。

### 2. App ↔ daemon 会话连接

- `XPCClient` 增加**一条长生命周期的会话连接**,在 App 整个生命周期内持有;这条连接的存活**即**总开关。日常的 status/config/pause 调用可复用它(或保留短连接做请求、由会话连接单独负责生命周期——实现时择一,倾向统一走会话连接)。
- daemon 侧在 `shouldAcceptNewConnection` 通过既有代码签名校验(`identifier "io.drawbridge.app"`,`XPCService.swift` / `DaemonController.swift:74`)后,把该连接登记为**当前会话**并 `startEnforcement()`;监听其 `invalidationHandler` / `interruptionHandler`,一旦失效即 `stopEnforcement()` + `exit(0)`。
- **App 侧自愈**:App 仍运行时若会话连接失效(daemon 崩溃),App 立即重连 → launchd 再次按需拉起 daemon → 重新布防。故「App 打开」始终意味着「尽力保持已布防」。图标在重连间隙显示 `arming…`。

### 3. 崩溃与清理(按需模型的核心健壮性)

已核对代码,崩溃在本设计下基本自愈:

- **utun 自清理**:utun 绑定在 daemon 的 `PF_SYSTEM` 控制 socket fd 上(`TunDevice.tun_open` / `close`)。进程死亡(干净或崩溃)→ 内核关闭 fd → utun 接口消失。
- **路由随接口消失**:拦截路由都是 `route add -net <cidr> -interface utunX`(`RouteController`)。utunX 消失后,内核会丢弃绑定其上的路由。
- **启动清理扫除(belt-and-suspenders)**:daemon 每次启动先扫除任何遗留的 Drawbridge utun 与悬挂路由(扫 `netstat -rn`,删指向已不存在接口的相关路由),再进入 listen-only。保证上次异常退出不影响本次。
- **干净退出路径**:`stopEnforcement()` 显式 `RouteController.stop()`(删所有已加路由)→ `TunDevice.close()` → `exit(0)`。

### 4. 登录时自动布防(可选,默认关闭)

- App 设置里加一个开关「登录时自动布防」。勾选 → 把 App 注册为**登录项**;取消 → 注销。
- 机制:登录项在登录后自动启动 App → App 建会话连接 → launchd 按需拉起 daemon → 自动布防。即「auto-arm」= 「auto-launch the App」,完全复用主机制。
- 注册方式实现时验证:优先 `SMAppService.mainApp`(登录项,与被拒的 daemon 注册不同,ad-hoc 通常可用);若 ad-hoc 下不可用则回退到 `~/Library/LaunchAgents` 下一个 `open` App 的 per-user LaunchAgent。此为实现细节,spec 不锁死。
- 默认关闭,符合 D1/D2 的手动模型;开启后仍存在登录→App 启动的短窗口(与所选模型固有一致)。

### 5. 安全

- 按需模型下任意进程可**触发** daemon 启动,但:(a) `shouldAcceptNewConnection` 的代码签名校验拒绝非 App 客户端;(b) idle-exit 守卫保证没拿到授权会话就退出。故「触发启动」无法转化为「指挥 daemon」或「留下常驻 daemon」。
- 代码签名校验维持现状(`identifier "io.drawbridge.app"`);审计 token 加固仍是既有 future work,不在本次范围。

## 组件改动清单

| 文件 | 改动 |
|------|------|
| `scripts/install.sh`、`scripts/install-daemon.sh` | plist 去 `RunAtLoad`/常驻 `KeepAlive`,保留 `MachServices`;安装不再 kickstart |
| `scripts/uninstall*.sh` | 确认 bootout 干净;无常驻进程需额外处理 |
| `Sources/DrawbridgeDaemon/main.swift` | 启动改为 listen-only + 启动清理扫除,不立即拦截 |
| `Sources/DrawbridgeDaemon/DaemonController.swift` | 拆出 `startEnforcement()`/`stopEnforcement()`;由会话生命周期驱动;idle-exit 守卫 |
| `Sources/DrawbridgeDaemon/XPCService.swift` | 登记/监听当前会话连接失效;失效即停并退出 |
| `Sources/DrawbridgeDaemon/RouteController.swift` / `TunDevice.swift` | 补充启动清理扫除逻辑(扫除遗留 utun/路由) |
| `app/Drawbridge/XPCClient.swift` | 增加长生命周期会话连接 + 失效自动重连 |
| `app/Drawbridge/AppModel.swift`、`Views/MenuContentView.swift` | 图标新增 `arming…`/`disconnected` 状态展示 |
| `app/Drawbridge/ServiceManager.swift` + 设置界面 | 「登录时自动布防」开关及登录项注册/注销 |
| `README.md` / `README.zh-CN.md` | 安装说明 + 「布防机制」说明改写 |
| `CLAUDE.md`、`docs/DESIGN.md` | 更新「daemon 常驻」相关描述为按需模型 |

## 关键时序

- **开 App**:App 启动 → 会话连接 Mach 服务 → launchd 按需拉起 daemon → daemon 校验+登记会话 → `startEnforcement()` → 图标 `arming…` → 就绪(🔒/🔓 视 on/off intranet)。
- **关 App(⌘Q)**:会话连接关闭 → daemon `stopEnforcement()`(删路由→关 utun)→ `exit(0)` → 无 root 进程、无拦截。
- **daemon 崩溃(App 仍开)**:会话失效 → App 立即重连 → launchd 重新拉起 daemon → 重新布防(图标短暂 `arming…`)。utun/路由已随崩溃进程自清理,新实例启动扫除兜底。
- **App 崩溃**:会话失效 → daemon `stopEnforcement()` + `exit(0)`。
- **重启后**:无 root 进程、不拦截;直到手动开 App(或若开启了「登录时自动布防」则登录后自动开)。

## 保持不变

- **暂停 10 分钟**:保留(不退出 App 前提下临时停拦截,应对 captive portal);图标反映暂停态。
- 配置在磁盘(root 拥有)、经 XPC 编辑、热应用;`whitelist` 键名不变。
- `DrawbridgeCore` 全部纯逻辑不动。

## 测试策略

- **单元(无需 root,`DrawbridgeCore` 及可纯化的部分)**:会话生命周期→enforcing 状态的纯决策(能抽出的部分)、启动清理扫除的路由集合计算。
- **集成 / 手动(root,真机)**:沿用 `spike/run-tun-spike.sh`、`scripts/finish-tun.sh` 验证按需拉起→拦截、关 App→放行、崩溃→无残留、重启→不设防、登录项开启→自动布防。
- 交付验收:开 App 后被拦截域名失败、控制域名可达;关 App 后同一域名恢复可达且 `netstat -rn` 无 Drawbridge 残留路由。

## 风险与权衡

- **fail-open 反转**(D1/D2):这是对项目第一优先级的有意反转,已由用户确认。README/文档必须明确「关 App / 重启未开 App 时不设防」,避免误以为常态保护。
- **按需拉起延迟**:开 App 到布防就绪有秒级延迟;`arming…` 状态如实展示,不谎报已布防。
- **登录项注册方式**:`SMAppService.mainApp` 在 ad-hoc 下的可用性需实现时验证,已备 LaunchAgent 回退。
- **启动清理扫除的匹配精度**:必须只删 Drawbridge 自己的 utun/路由,不误删用户其它 utun/路由;以接口名 + 已加路由集合为准,谨慎匹配。
