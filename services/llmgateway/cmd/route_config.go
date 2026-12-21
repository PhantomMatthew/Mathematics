package main

import (
	"fmt"
	"log"
	"net"
	"os"
	"strconv"
	"sync"

	"github.com/nacos-group/nacos-sdk-go/v2/clients"
	"github.com/nacos-group/nacos-sdk-go/v2/common/constant"
	"github.com/nacos-group/nacos-sdk-go/v2/vo"
	"gopkg.in/yaml.v3"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/router"
)

func applyRouteConfig(rt *router.Router, raw string) error {
	var cfg router.Config
	if err := yaml.Unmarshal([]byte(raw), &cfg); err != nil {
		return fmt.Errorf("parse routes: %w", err)
	}
	if len(cfg.Routes) == 0 {
		return fmt.Errorf("routes must not be empty")
	}
	for taskType, route := range cfg.Routes {
		if taskType == "" || route.Primary.Provider == "" || route.Primary.Model == "" {
			return fmt.Errorf("route %q requires a primary provider and model", taskType)
		}
		for id, alternative := range route.Alternatives {
			if !validRouteID(id) || alternative.Primary.Provider == "" || alternative.Primary.Model == "" {
				return fmt.Errorf("route %q alternative %q requires a valid ID, primary provider and model", taskType, id)
			}
		}
	}
	rt.UpdateRoutes(cfg.Routes)
	return nil
}

func validRouteID(id string) bool {
	if len(id) == 0 || len(id) > 64 || id[0] < 'a' || id[0] > 'z' {
		return false
	}
	for i := 1; i < len(id); i++ {
		c := id[i]
		if (c < 'a' || c > 'z') && (c < '0' || c > '9') && c != '-' && c != '_' {
			return false
		}
	}
	return true
}

func startNacosRouteWatch(rt *router.Router) (func(), error) {
	dataID := os.Getenv("LLM_GATEWAY_CONFIG_DATA_ID")
	if dataID == "" {
		return func() {}, nil
	}
	addr := os.Getenv("NACOS_ADDR")
	if addr == "" {
		return nil, fmt.Errorf("LLM_GATEWAY_CONFIG_DATA_ID requires NACOS_ADDR")
	}
	host, portText, err := net.SplitHostPort(addr)
	if err != nil {
		host = addr
		portText = "8848"
	}
	port, err := strconv.ParseUint(portText, 10, 64)
	if err != nil {
		return nil, fmt.Errorf("parse NACOS_ADDR port: %w", err)
	}
	clientConfig := constant.NewClientConfig(
		constant.WithNamespaceId(os.Getenv("NACOS_NAMESPACE")),
		constant.WithTimeoutMs(5000),
		constant.WithNotLoadCacheAtStart(true),
		constant.WithLogLevel("warn"),
		constant.WithCacheDir(os.TempDir()+"/nacos/cache"),
		constant.WithLogDir(os.TempDir()+"/nacos/log"),
		constant.WithUsername(os.Getenv("NACOS_USERNAME")),
		constant.WithPassword(os.Getenv("NACOS_PASSWORD")),
	)
	client, err := clients.NewConfigClient(vo.NacosClientParam{
		ClientConfig: clientConfig,
		ServerConfigs: []constant.ServerConfig{{
			IpAddr: host,
			Port:   port,
		}},
	})
	if err != nil {
		return nil, fmt.Errorf("create Nacos config client: %w", err)
	}
	group := os.Getenv("NACOS_CONFIG_GROUP")
	if group == "" {
		group = "DEFAULT_GROUP"
	}
	param := vo.ConfigParam{DataId: dataID, Group: group}
	raw, err := client.GetConfig(param)
	if err != nil {
		client.CloseClient()
		return nil, fmt.Errorf("get Nacos route config: %w", err)
	}
	if err := applyRouteConfig(rt, raw); err != nil {
		client.CloseClient()
		return nil, fmt.Errorf("initial Nacos route config: %w", err)
	}
	if err := client.ListenConfig(vo.ConfigParam{
		DataId: dataID,
		Group:  group,
		OnChange: func(namespace, group, dataID, raw string) {
			if err := applyRouteConfig(rt, raw); err != nil {
				log.Printf("Nacos route update rejected data_id=%s: %v", dataID, err)
				return
			}
			log.Printf("Nacos routes updated data_id=%s", dataID)
		},
	}); err != nil {
		client.CloseClient()
		return nil, fmt.Errorf("listen Nacos route config: %w", err)
	}
	log.Printf("Nacos route watch started data_id=%s group=%s", dataID, group)
	var once sync.Once
	return func() {
		once.Do(func() {
			if err := client.CancelListenConfig(param); err != nil {
				log.Printf("cancel Nacos route watch: %v", err)
			}
			client.CloseClient()
		})
	}, nil
}
