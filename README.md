# SmartRoute Lite

根据 SmartRoute 重写的 macOS **双网卡分流工具**：**内网走网线、外网走 Wi-Fi**。
分流由守护进程完成，**全程不修改系统路由表**；应用启动时自动安装守护进程，**零配置、零密码、傻瓜式使用**。

## 工作原理（与 SmartRoute 原版的区别）

| | SmartRoute（原版） | SmartRoute Lite（本项目） |
|---|---|---|
| 分流机制 | helper 执行 `route add` 修改系统路由表 | PAC + 本地分流代理（出站 socket 绑定网卡），零路由改动 |
| 特权组件 | `/usr/local/libexec/smartroute-helper`（需管理员密码） | 用户级 LaunchAgent `com.smartroute.lite.agent`（**无需密码**，登录自启、崩溃自动拉起） |
| 内网流量 | 系统路由指向网关 | 命中规则 → 本地 SOCKS5 `127.0.0.1:51902`（出站绑定网线网卡） |
| 外网流量 | 默认路由 | DIRECT → 走默认路由 = Wi-Fi（可选"Wi-Fi 服务优先"排序） |
| 图标 | 无自定义图标（系统默认） | 同样无自定义图标，保持一致 |
| 回退 | 需手动清理路由 | 关闭分流/卸载守护进程即恢复直连，无残留 |

```
浏览器等遵循系统代理的程序
   │  PAC: http://127.0.0.1:51901/proxy.pac
   ├─ 命中内网规则（网段/域名）──→ 本地分流代理 127.0.0.1:51902
   │                                └─ 出站 socket 绑定网线网卡 ──→ 内网
   └─ 未命中 ──→ DIRECT ──→ 默认路由（Wi-Fi）──→ 外网

SmartRouteLite.app（菜单栏，无特权）
   │ 本地 API（127.0.0.1:51901，写接口需令牌）
   └─ 守护进程（LaunchAgent）
        · 动态 PAC / 控制接口 / 内建分流代理
        · networksetup 应用系统代理（【不执行任何 route 命令】）
        · 网络变化自动重应用 · SIGTERM 自动恢复直连
```

## 端口（全部 50000 开头，仅监听本机回环）

| 端口 | 用途 |
|---|---|
| 51901 | 守护进程 PAC / 控制 API |
| 51902 | 内建分流代理（SOCKS5，出站绑定网线网卡） |

## 使用

1. `SmartRouteLite.app` 拖入 Applications → 双击打开。
2. 首次打开如提示隔离：`xattr -cr /Applications/SmartRouteLite.app`
3. 应用自动安装并拉起守护进程（约 2 秒），状态变 🟢 即分流已开启。
4. 默认规则：10/8、172.16/12 内网走网线；192.168/16 可能与家庭 Wi-Fi 同段默认停用，按需启用。
5. 菜单栏 ↱ 图标可开关分流、打开控制窗口（规则/出口/日志）。

终端程序（不走系统代理）：

```bash
export all_proxy=socks5h://127.0.0.1:51902
ssh -o ProxyCommand='nc -X 5 -x 127.0.0.1:51902 %h %p' user@10.66.x.x
```

## 目录

```
smartroute-lite/
├── Sources/
│   ├── Shared.swift      # 配置模型、CIDR/域名校验、PAC 生成（两端共用）
│   ├── DaemonMain.swift  # 守护进程：PAC/API + 网卡绑定分流代理（SOCKS5）
│   └── AppMain.swift     # 菜单栏应用：自动安装守护进程 + 规则 UI
├── Resources/
│   ├── Info.plist
│   └── 使用说明.txt
└── build.sh              # 一键构建 .app + DMG
```

## 构建

```bash
./build.sh
# 产物：
#   build/SmartRouteLite.app
#   build/SmartRouteLite-macOS-AppleSilicon.dmg
```

## 守护进程 API（本机回环，写接口校验 X-Auth-Token）

| 端点 | 方法 | 说明 |
|---|---|---|
| `/proxy.pac` | GET | 动态 PAC 文件 |
| `/api/status` | GET | 运行状态（含活动网卡列表、`routesTouched:false`） |
| `/api/config` | GET/POST | 读取/整体提交配置 |
| `/api/proxy` | POST | `{"action":"on"/"off"}` 开关分流 |
| `/api/log` | GET | 守护进程日志尾部 |

## 测试模式

```bash
SR_CONFIG_DIR=/tmp/srlite-test SR_NO_SYSTEM=1 ./build/smartroute-lite-daemon
# SR_NO_SYSTEM=1：不修改任何系统代理/路由（CI 与本机验证用）
```

## 已知环境注意事项

* 若机器上有 Surge / Clash 等网络扩展或系统代理类工具，会与本工具争抢系统
  代理设置，建议代理类工具使用 TUN 模式（本工具不改路由表，与 TUN 互不干扰）。
* 出口模式可切换"外部 SOCKS5/HTTP"（如 EasyConnect 容器 127.0.0.1:61002），
  适配 VPN 场景；默认"内网走网线（内建代理）"适配双网卡场景。
* 部分终端程序不遵循系统代理，用上文 `all_proxy` / `ProxyCommand`。
