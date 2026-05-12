package mihomo

import (
	"fmt"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"sync"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
	"github.com/metacubex/mihomo/hub/executor"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/tunnel/statistic"

	"go.uber.org/automaxprocs/maxprocs"
)

type AppleNetworkinterface interface {
	WritePacket(payload []byte) int64
}

type PlatformInterface interface {
	OpenTun(options TunOptions) (int32, error)
	Print(log string)
}

type TunOptions interface {
	GetAutoRoute() bool
	GetIPv4Address() string
	GetIPv4Mask() string
	GetIPv6Address() string
	GetIPv6Prefix() int32
	GetMTU() int32
	GetStrictRoute() bool
}

type PlatformInterfaceBridge struct{}

type mobileTunOptions struct {
	autoRoute   bool
	ipv4Address string
	ipv4Mask    string
	ipv6Address string
	ipv6Prefix  int32
	mtu         int32
	strictRoute bool
}

var (
	mu            sync.Mutex
	running       bool
	tunnelFD      int32 = -1
	networkWriter AppleNetworkinterface
)

func (b *PlatformInterfaceBridge) OpenTun(options TunOptions) (int32, error) {
	return -1, fmt.Errorf("PlatformInterfaceBridge.OpenTun must be implemented by the iOS host")
}

func (o *mobileTunOptions) GetAutoRoute() bool {
	return o.autoRoute
}

func (o *mobileTunOptions) GetIPv4Address() string {
	return o.ipv4Address
}

func (o *mobileTunOptions) GetIPv4Mask() string {
	return o.ipv4Mask
}

func (o *mobileTunOptions) GetIPv6Address() string {
	return o.ipv6Address
}

func (o *mobileTunOptions) GetIPv6Prefix() int32 {
	return o.ipv6Prefix
}

func (o *mobileTunOptions) GetMTU() int32 {
	return o.mtu
}

func (o *mobileTunOptions) GetStrictRoute() bool {
	return o.strictRoute
}

func RegisterAppleNetworkInterface(packetFlow AppleNetworkinterface) {
	networkWriter = packetFlow
}

func WriteAppleNetworkInterfacePacket(data []byte) {
	if networkWriter != nil {
		networkWriter.WritePacket(data)
	}
}

func GetTunnelFileDescriptor() int32 {
	return tunnelFD
}

func GetVersion() string {
	return C.Version
}

func InitForceFree(maxMemory int64, interval int64) {
	runtime.GC()
}

func QueryStatistics(tag string, direct string) int64 {
	switch direct {
	case "up":
		up, _ := statistic.DefaultManager.Now()
		return up
	case "down":
		_, down := statistic.DefaultManager.Now()
		return down
	case "upTotal":
		upTotal, _ := statistic.DefaultManager.Total()
		return upTotal
	case "downTotal":
		_, downTotal := statistic.DefaultManager.Total()
		return downTotal
	default:
		return 0
	}
}

func StartVPN(platform PlatformInterface, homeDir string, configString string) string {
	mu.Lock()
	defer mu.Unlock()

	_, _ = maxprocs.Set(maxprocs.Logger(func(string, ...any) {}))

	if running {
		executor.Shutdown()
		running = false
	}

	if homeDir != "" {
		absoluteHomeDir, err := filepath.Abs(homeDir)
		if err != nil {
			return err.Error()
		}
		if err := os.MkdirAll(absoluteHomeDir, 0o755); err != nil {
			return err.Error()
		}
		C.SetHomeDir(absoluteHomeDir)
	}

	if configString == "" {
		return "empty config string"
	}

	if platform != nil {
		platform.Print("mihomo starting")
	}

	cfg, err := executor.ParseWithBytes([]byte(configString))
	if err != nil {
		return err.Error()
	}

	if err := attachPlatformTun(platform, cfg); err != nil {
		return err.Error()
	}

	hub.ApplyConfig(cfg)
	running = true
	return ""
}

func StopVPN() {
	mu.Lock()
	defer mu.Unlock()

	if running {
		executor.Shutdown()
		running = false
	}

	tunnelFD = -1
}

func attachPlatformTun(platform PlatformInterface, cfg *config.Config) error {
	if platform == nil || !cfg.General.Tun.Enable || cfg.General.Tun.FileDescriptor != 0 {
		return nil
	}

	options := newMobileTunOptions(cfg.General.Tun)
	fd, err := platform.OpenTun(options)
	if err != nil {
		return fmt.Errorf("open iOS tun: %w", err)
	}
	if fd <= 0 {
		return fmt.Errorf("open iOS tun returned invalid file descriptor %d", fd)
	}

	tunnelFD = fd
	cfg.General.Tun.FileDescriptor = int(fd)
	return nil
}

func newMobileTunOptions(tun LC.Tun) TunOptions {
	ipv4Address, ipv4Mask := firstIPv4(tun.Inet4Address)
	ipv6Address, ipv6Prefix := firstIPv6(tun.Inet6Address)
	mtu := tun.MTU
	if mtu == 0 {
		mtu = 9000
	}

	return &mobileTunOptions{
		autoRoute:   tun.AutoRoute,
		ipv4Address: ipv4Address,
		ipv4Mask:    ipv4Mask,
		ipv6Address: ipv6Address,
		ipv6Prefix:  ipv6Prefix,
		mtu:         int32(mtu),
		strictRoute: tun.StrictRoute,
	}
}

func firstIPv4(prefixes []netip.Prefix) (string, string) {
	for _, prefix := range prefixes {
		if prefix.Addr().Is4() {
			return prefix.Addr().String(), ipv4Mask(prefix.Bits())
		}
	}
	return "198.18.0.1", "255.255.255.252"
}

func firstIPv6(prefixes []netip.Prefix) (string, int32) {
	for _, prefix := range prefixes {
		if prefix.Addr().Is6() {
			return prefix.Addr().String(), int32(prefix.Bits())
		}
	}
	return "fdfe:dcba:9876::1", 126
}

func ipv4Mask(bits int) string {
	if bits < 0 || bits > 32 {
		return "255.255.255.252"
	}
	mask := net.CIDRMask(bits, 32)
	if len(mask) != net.IPv4len {
		return "255.255.255.252"
	}
	return net.IPv4(mask[0], mask[1], mask[2], mask[3]).String()
}
