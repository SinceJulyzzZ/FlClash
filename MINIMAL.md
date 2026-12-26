# FlClash Minimal

`minimal` 分支基于 `custom/proxy-ip-quality` 精简而来，目标是将 FlClash 裁剪为一个仅面向桌面端（Windows / macOS）的轻量级代理客户端，只保留核心代理、分流规则、系统代理 / TUN 与节点 IP 纯净度探测功能。

## 保留的功能

### 1. 平台与构建
- **支持平台**：Windows (`x64` / `arm64`)、macOS (`arm64` / `x64`)
- **桌面内核与提权**：`concord/`（Rust 核心子模块）、`services/helper/`（Windows TUN Helper 服务）、macOS setuid 提权、`plugins/native/`（系统托盘、桌面 IPC、单实例锁）、`plugins/prism_ui/`、`plugins/setup/`
- **打包工作流**：`.github/workflows/custom-build.yaml`（按需构建 Windows / macOS 并支持发布 GitHub Release）

### 2. 四个主界面
- **仪表盘（Dashboard）**
  - 内核启动 / 停止控制卡（连接状态、运行时间、异常原因）
  - 出站模式切换：规则（Rule）/ 全局（Global）/ 直连（Direct）
  - 网络接管开关：系统代理（System Proxy）与 TUN
  - 实时上下行网速与总流量卡片
  - 当前订阅卡片（名称、更新时间、剩余有效期、流量进度条与快捷刷新）
- **代理（Proxies）**
  - 策略组列表 / 标签页切换、节点选择、搜索过滤、排序、隐藏超时节点、一键延迟测速
  - **IPPure 节点质量探测**：测速成功后自动经节点探测出口 IP，在节点卡片底部展示归属地、IP 属性（住宅/机房·原生/广播）、出口 IP 与纯净度分值；点击可打开完整详情弹窗（国家/地区/城市/时区/经纬度/ASN/组织/刷新/复制）
- **配置 / 订阅（Profiles）**
  - 导入订阅 URL、导入本地配置文件、分享链接解析
  - 订阅编辑（名称、URL、自动更新开关与周期）、排序、手动/定时刷新、切换与删除
  - 完整保留订阅自带分流规则与 GeoIP / GeoSite 匹配（`assets/data/GEOIP.metadb`、`assets/data/GEOSITE.dat`）
- **设置（Tools）**
  - **网络**：系统代理开关与绕过域名（Bypass Domain）、TUN 开关与绕过局域网路由（Bypass Private Route）
  - **通用**：开机自启、静默启动、自动运行、关闭时最小化到托盘、混合端口（Mixed Port）、允许局域网连接（Allow LAN）、测速超时、切换节点自动断开旧连接
  - **外观与语言**：亮色 / 暗色 / 跟随系统、主题主色与自定义调色板；仅保留中文与英文（`arb/intl_zh.arb`、`arb/intl_en.arb`）
  - **关于**：版本信息与清理应用数据

### 3. 桌面系统集成与存储
- 系统托盘菜单（切换模式、节点、系统代理、TUN、退出）
- 窗口位置/尺寸记忆、隐藏恢复与单实例锁
- Drift 本地数据库精简为仅 1 张 `Profiles` 表

## 已移除的内容

- **平台与周边目录**：`android/`、`linux/`、`site/`、`snapshots/`、`assets_source/`、`shaders/`、`integration_test/`、官方多余 workflow、`changelog.json` / `CHANGELOG.md`、其余 5 套语言包（`es`/`fr`/`ja`/`ko`/`ru`）
- **非核心功能**：MITM / HTTPS 抓包解密、Tailscale / Tailnet、自定义配置构建 / Extend / 脚本 / 手动规则与规则集覆写 / 图标集 / 资源页、内置 YAML 代码编辑器（`code_forge`、`re_highlight`）、请求 / 连接 / DNS / 内存监控、流量统计（`usage`）、日志页、上游 IP 质量 / 服务状态 / 3D 国旗地球、备份恢复与 WebDAV、扫码与 TV 投送、全局快捷键、按需 Wi-Fi SSID、Android 分应用代理、Liquid Glass / 侧边栏模糊 / 纯黑 / 动态取色 / 字体 / 缩放 / 实时预览、自动更新检查、开发者模式、免责声明以及外控 / DNS / NTP / Sniffer / TUN 细粒度覆写页面
- **依赖精简**：移除了 20+ 第三方依赖与多余字体资源

## 构建与打包

在 GitHub Actions 中手动触发 `Custom Build` 工作流并选择目标平台，或推送 `custom-*` 标签自动构建全部 4 个桌面目标：

```bash
# 本地静态检查
flutter pub get
flutter analyze --no-fatal-infos

# 本地打包（在对应桌面平台执行）
dart tool/package.dart windows --env stable -v
dart tool/package.dart macos --arch arm64 --env stable -v
```
