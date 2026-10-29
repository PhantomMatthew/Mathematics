package grpcx

import (
	"fmt"
	"net"
	"os"
	"strconv"

	"github.com/nacos-group/nacos-sdk-go/v2/clients"
	"github.com/nacos-group/nacos-sdk-go/v2/clients/naming_client"
	"github.com/nacos-group/nacos-sdk-go/v2/common/constant"
	"github.com/nacos-group/nacos-sdk-go/v2/vo"
)

// nacosRegistry 封装 Nacos 命名客户端，负责实例的注册与注销。
type nacosRegistry struct {
	client      naming_client.INamingClient
	serviceName string
	ip          string
	port        uint64
}

// newNacosRegistry 依据 NACOS_ADDR（host:port，缺省端口 8848）创建命名客户端，
// 并解析监听地址中的端口与本机出站 IP（朝注册中心方向，离线环境回退 127.0.0.1）。
// 可选环境变量：NACOS_NAMESPACE（命名空间 ID）、
// NACOS_USERNAME/NACOS_PASSWORD（Nacos 开启鉴权时的凭据，缺省空 = 匿名）。
func newNacosRegistry(serviceName, listenAddr string) (*nacosRegistry, error) {
	host, portStr, err := net.SplitHostPort(os.Getenv("NACOS_ADDR"))
	if err != nil {
		// 仅给了主机名：补默认端口
		host = os.Getenv("NACOS_ADDR")
		portStr = "8848"
	}
	nacosPort, err := strconv.ParseUint(portStr, 10, 64)
	if err != nil {
		return nil, fmt.Errorf("NACOS_ADDR 端口非法 %q: %w", portStr, err)
	}

	_, listenPortStr, err := net.SplitHostPort(listenAddr)
	if err != nil {
		return nil, fmt.Errorf("监听地址 %q 无法解析端口: %w", listenAddr, err)
	}
	listenPort, err := strconv.ParseUint(listenPortStr, 10, 64)
	if err != nil {
		return nil, fmt.Errorf("监听地址 %q 端口非法: %w", listenAddr, err)
	}

	serverConfigs := []constant.ServerConfig{{
		IpAddr: host,
		Port:   nacosPort,
	}}
	clientConfig := constant.NewClientConfig(
		constant.WithNamespaceId(os.Getenv("NACOS_NAMESPACE")),
		constant.WithTimeoutMs(5000),
		constant.WithNotLoadCacheAtStart(true),
		constant.WithLogLevel("warn"),
		constant.WithCacheDir(os.TempDir()+"/nacos/cache"),
		constant.WithLogDir(os.TempDir()+"/nacos/log"),
		// Nacos 服务端开启鉴权（nacos.core.auth.enabled）时必填，缺省空 = 匿名（现状）
		constant.WithUsername(os.Getenv("NACOS_USERNAME")),
		constant.WithPassword(os.Getenv("NACOS_PASSWORD")),
	)
	client, err := clients.NewNamingClient(vo.NacosClientParam{
		ClientConfig:  clientConfig,
		ServerConfigs: serverConfigs,
	})
	if err != nil {
		return nil, fmt.Errorf("创建 nacos 命名客户端: %w", err)
	}

	return &nacosRegistry{
		client:      client,
		serviceName: serviceName,
		ip:          outboundIP(net.JoinHostPort(host, portStr)),
		port:        listenPort,
	}, nil
}

// register 注册临时实例（ephemeral），健康检查依赖 SDK 自动心跳。
func (r *nacosRegistry) register() error {
	_, err := r.client.RegisterInstance(vo.RegisterInstanceParam{
		Ip:          r.ip,
		Port:        r.port,
		ServiceName: r.serviceName,
		Weight:      10,
		Enable:      true,
		Healthy:     true,
		Ephemeral:   true,
	})
	return err
}

// deregister 注销实例；进程优雅退出时调用。
func (r *nacosRegistry) deregister() error {
	_, err := r.client.DeregisterInstance(vo.DeregisterInstanceParam{
		Ip:          r.ip,
		Port:        r.port,
		ServiceName: r.serviceName,
		Ephemeral:   true,
	})
	return err
}

// outboundIP 通过向目标地址建立 UDP 连接（不实际发包）取本机出站 IP；
// 失败时回退 127.0.0.1。
func outboundIP(target string) string {
	conn, err := net.Dial("udp", target)
	if err != nil {
		return "127.0.0.1"
	}
	defer conn.Close()
	if addr, ok := conn.LocalAddr().(*net.UDPAddr); ok {
		return addr.IP.String()
	}
	return "127.0.0.1"
}
