# iOS 构建说明

## 架构

构建流程分为四步：

1. 拉取 `MetaCubeX/mihomo` 的指定 ref。
2. 将 `BuildSupport/mihomo-mobile/mihomo.go` 注入到临时源码目录的 `mobile/` 包。
3. 使用 `github.com/sagernet/gomobile` 执行 `gomobile bind -target=ios`。
4. 校验产物包含真机和模拟器 slice，并确认导出符号是 `MihomoStartVPN` 而不是 `MihomoMihomoStartVPN`。

## iOS TUN 接入

wrapper 在启动时先解析 mihomo 配置。如果配置启用了 `tun.enable` 且没有显式传入 `tun.file-descriptor`，wrapper 会调用 iOS 宿主实现的 `PlatformInterface.OpenTun`。

宿主需要在 `OpenTun` 中：

1. 根据 `TunOptions` 创建 `NEPacketTunnelNetworkSettings`。
2. 调用 `setTunnelNetworkSettings`。
3. 从 `packetFlow` 取出 utun file descriptor。
4. 把 fd 返回给 mihomo wrapper。

wrapper 会把返回的 fd 写入 `cfg.General.Tun.FileDescriptor`，再调用 `hub.ApplyConfig(cfg)`，让 mihomo 的 sing-tun listener 使用 iOS 已创建的 utun。

## 产物命名

脚本输出的构建目录带 ref，方便区分版本：

```text
Mihomo-v1.19.24.xcframework
```

内部 framework/module 名称保持为 `Mihomo`，这样 App 侧 Swift 可以继续：

```swift
import Mihomo
```

并调用：

```swift
MihomoStartVPN(platform, homeDir, yaml)
MihomoStopVPN()
MihomoGetVersion()
```
