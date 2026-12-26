# Custom Fork Guide

This repository (`SinceJulyzzZ/FlClash`) is a personal fork of `concord-net/FlClash` maintained for long-term upstream tracking with minimal merge conflicts.

## Goals and Maintenance Rules

1. **Minimize upstream diff**: Keep custom code isolated in standalone files (`lib/custom/`, `test/custom/`, `.github/workflows/custom-build.yaml`, `CUSTOM.md`). Touch upstream files only for thin hook-in points, and leave official workflows (`build.yaml`, `issue-gate.yaml`, `pages.yaml`) and the dashboard's built-in IP logic untouched.
2. **Branch hygiene**:
   - `main` stays 100% identical to `upstream/main` (`https://github.com/concord-net/FlClash.git`) so it can always fast-forward cleanly.
   - All custom commits live on `custom/proxy-ip-quality` (currently the repository's default branch so GitHub Actions exposes `Custom Build`).
3. **Keep this document current**: Whenever a custom feature, upstream hook-in point, or build option changes, update the inventory below in the same commit.
4. **Git author identity**: Before the first `git commit` or `git rebase` in a fresh environment, run `gh auth status` (when `gh` is available) and verify `git config user.email` is not `noreply@github.com` so commits are attributed to the fork owner instead of GitHub's `web-flow` account.

## Current Customizations

### 1. Proxy Card IP Region, Type, and Quality (IPPure)

- **Purpose**: Automatically probe each proxy node's exit IP after a successful delay test and show its region, IP attributes, and purity score directly on the proxy card, with a tap-to-open detail sheet.
- **Data source**: Single request per node routed through that node via `core.api.probeOutboundIp` to IPPure MyIP-Info-API (`https://my.ippure.com/v1/info`).
- **Card UI**: Renders a 2-line block at the bottom of each proxy card:
  - Line 1: region pill (`countryCode·regionCode`, e.g. `US·CA`, deduplicated to `HK` when empty/identical) + attribute pill (residential/hosting + native/broadcast, e.g. `机房·原生`, `住宅·原生`)
  - Line 2: exit IP address (respects `hideIp`) on the left + purity & score pill (`质量 优 37`, colored `0–39` good/green, `40–69` normal/neutral, `70–79` risky/warning, `80–100` extreme/error) on the right
  - Failed probes show a tappable retry tag; ready rows open the IPPure detail sheet.
- **Detail sheet**: Shows IP address (respects `hideIp`, tap to copy), fraud score & level, IP type, origin (native/broadcast), full location (country, region, city, postal code, timezone, coordinates), organization, ASN, source (`IPPure`), and a refresh button.
- **Standalone files**:
  - `lib/custom/proxy_ip_probe.dart`
  - `lib/custom/proxy_ip_detail_sheet.dart`
  - `lib/custom/ip_quality_labels.dart`
  - `lib/widgets/detail_row.dart`
  - `test/custom/proxy_ip_probe_test.dart`
- **Upstream hook-in points** (minimal):
  - `lib/providers/action.dart` (1 import)
  - `lib/providers/actions/proxies.dart` (enqueue probe when delay `> 0`; cancel pending probes on cancel)
  - `lib/views/proxies/card.dart` (render `ProxyIpQualityRow` at card bottom)
  - `lib/views/proxies/common.dart` (add `proxyIpInfoExtraHeight` to `getItemHeight`)
  - `arb/intl_en.arb`, `arb/intl_zh.arb` (11 IPPure localization keys) + regenerated `lib/l10n/`
  - `test/widgets/proxy_card_focus_test.dart` (adjusted for the updated card height)
  - `tool/check_coverage.dart` (add `'custom': 75.0` floor in `_groupFloors` for `lib/custom/`)

### 2. Standalone On-Demand Desktop Packaging Workflow

- **File**: `.github/workflows/custom-build.yaml` (`Custom Build`)
- **Behavior**:
  - Windows & macOS targets only (`windows_x64`, `windows_arm64`, `macos_arm64`, `macos_intel`); Android and Linux targets are removed on `minimal`.
  - Manual runs (`workflow_dispatch`) default all platform toggles to `false` so only explicitly selected targets are built.
  - Optional `publish_release` & `release_tag` inputs publish artifacts directly to GitHub Releases; pushing a `custom-*` tag builds all 4 desktop targets and publishes a Release automatically.

### 3. Minimal Branch (`minimal`)

- **Goal**: Strip FlClash down to a lightweight desktop-only (Windows & macOS) proxy client keeping subscription built-in routing rules (Rule / Global / Direct + GeoIP/GeoSite), System Proxy & TUN, proxy node switching/delay testing, and IPPure proxy card IP quality probing.
- **Removed**: Android & Linux platforms, MITM/HTTPS decryption, Tailscale/Tailnet, Custom Profiles/Extend/Scripts/Rules/Providers/IconSets/Resources, Code Editor (`code_forge`), Requests/Connections/DNS/Memory monitors, Traffic Usage statistics, Logs viewer, Upstream IP Quality/Service Status/3D Flag Globe, Backup/WebDAV, QR Scanner/TV send, Hotkeys, On-Demand Wi-Fi, Access Control, extra theme features, auto-updater, developer mode, disclaimer, extra locales (`es`/`fr`/`ja`/`ko`/`ru`), and peripheral repo directories (`site/`, `snapshots/`, `assets_source/`).

## Syncing Upstream Updates

```bash
git fetch upstream
git checkout main
git merge --ff-only upstream/main
git push origin main

git checkout custom/proxy-ip-quality
git rebase main
git push --force-with-lease origin custom/proxy-ip-quality
```

When upstream bumps SDK/toolchain versions, check `.github/workflows/build.yaml` and sync `FLUTTER_VERSION`, `GO_VERSION`, `LLVM_MINGW_VERSION`, `NDK_VERSION`, and `CA_BUNDLE` in `.github/workflows/custom-build.yaml`.
