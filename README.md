# iMihomoCore

iMihomoCore 是 mihomo iOS 内核构建仓库。它不包含 iOS App 代码，只负责从官方 `MetaCubeX/mihomo` 拉取源码，注入 iOS mobile wrapper，并用 `gomobile` 构建 `Mihomo.xcframework`。

## 目标

- 自动追踪官方 mihomo 的 `vX.Y.Z` tag。
- 为 iOS 真机和模拟器构建 `Mihomo.xcframework`。
- 导出和 helloai demo 兼容的 Objective-C/Swift API 名称，例如 `MihomoStartVPN`、`MihomoStopVPN`、`MihomoGetVersion`。
- 通过 GitHub Actions 产出 zip artifact，可选发布到 GitHub Release。

## 本地构建

需要 macOS、Xcode、Go 以及网络访问。

```bash
./scripts/build-mihomo-ios.sh --ref v1.19.24
```

不传 `--ref` 时，脚本会解析官方仓库最新的语义化 `vX.Y.Z` tag。

构建产物：

```text
artifacts/Mihomo-<ref>.xcframework
artifacts/Mihomo-<ref>.xcframework.zip
artifacts/Mihomo-<ref>.metadata.json
```

## GitHub Actions

`.github/workflows/build-mihomo-ios.yml` 支持三种触发方式：

- `workflow_dispatch`: 手动指定 mihomo ref，可选择发布 Release。
- `schedule`: 每天自动构建最新官方 tag。
- `push`: wrapper、脚本或 workflow 变更时构建。

## 仓库边界

- 这个仓库只负责 mihomo iOS core 构建。
- `iClash` App 仓库只消费这里产出的 `Mihomo.xcframework`，不负责拉取或构建 mihomo 官方源码。
- 构建过程会临时修改拉下来的 mihomo 工作区，但不会把官方源码 vendor 到本仓库。
