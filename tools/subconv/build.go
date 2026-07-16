package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

type buildOptions struct {
	NodesPath  string
	OutputPath string
	Mode       string
	Selected   string
	TCPPort    int
	UDPPort    int
	UDPEnabled bool
	RulesDir   string
	RuntimeDir string
	LogPath    string
	LogLevel   string
}

func readNodeSet(path string) (NodeSet, error) {
	raw, err := readLimited(path)
	if err != nil {
		return NodeSet{}, err
	}
	decoder := json.NewDecoder(strings.NewReader(string(raw)))
	decoder.UseNumber()
	var set NodeSet
	if err := decoder.Decode(&set); err != nil {
		return NodeSet{}, err
	}
	if set.Version != nodeSetVersion {
		return NodeSet{}, fmt.Errorf("unsupported node set version %d", set.Version)
	}
	set.Nodes, _ = normalizeNodes(set.Nodes)
	if len(set.Nodes) == 0 {
		return NodeSet{}, fmt.Errorf("node set is empty")
	}
	return set, nil
}

func buildConfig(options buildOptions) (map[string]any, error) {
	set, err := readNodeSet(options.NodesPath)
	if err != nil {
		return nil, err
	}
	if options.TCPPort < 1024 || options.TCPPort > 65535 || options.UDPPort < 1024 || options.UDPPort > 65535 || options.TCPPort == options.UDPPort {
		return nil, fmt.Errorf("invalid transparent proxy ports")
	}
	switch options.Mode {
	case "china_direct", "global", "direct":
	default:
		return nil, fmt.Errorf("unsupported routing mode %q", options.Mode)
	}
	if options.LogLevel == "" {
		options.LogLevel = "warn"
	}
	switch options.LogLevel {
	case "trace", "debug", "info", "warn", "error", "fatal", "panic":
	default:
		return nil, fmt.Errorf("invalid log level %q", options.LogLevel)
	}

	nodeTags := make([]string, 0, len(set.Nodes))
	outbounds := make([]any, 0, len(set.Nodes)+4)
	for _, node := range set.Nodes {
		nodeTags = append(nodeTags, stringValue(node, "tag"))
		outbounds = append(outbounds, node)
	}
	outbounds = append(outbounds, map[string]any{
		"type":                        "urltest",
		"tag":                         "auto",
		"outbounds":                   nodeTags,
		"url":                         "https://www.gstatic.com/generate_204",
		"interval":                    "5m",
		"tolerance":                   100,
		"idle_timeout":                "30m",
		"interrupt_exist_connections": false,
	})
	selectorChoices := append([]string{"auto"}, nodeTags...)
	selected := options.Selected
	if selected == "" || !contains(selectorChoices, selected) {
		selected = "auto"
	}
	outbounds = append(outbounds,
		map[string]any{
			"type":                        "selector",
			"tag":                         "proxy",
			"outbounds":                   selectorChoices,
			"default":                     selected,
			"interrupt_exist_connections": false,
		},
		map[string]any{"type": "direct", "tag": "direct"},
		map[string]any{"type": "block", "tag": "block"},
	)

	inbounds := []any{
		map[string]any{
			"type":        "redirect",
			"tag":         "redirect-in",
			"listen":      "0.0.0.0",
			"listen_port": options.TCPPort,
		},
	}
	if options.UDPEnabled {
		inbounds = append(inbounds, map[string]any{
			"type":        "tproxy",
			"tag":         "tproxy-in",
			"listen":      "0.0.0.0",
			"listen_port": options.UDPPort,
			"network":     "udp",
		})
	}

	routeRules := []any{
		map[string]any{"action": "sniff", "timeout": "300ms"},
		map[string]any{"ip_is_private": true, "action": "route", "outbound": "direct"},
	}
	ruleSets := make([]any, 0, 2)
	finalOutbound := "proxy"
	if options.Mode == "direct" {
		finalOutbound = "direct"
	}
	if options.Mode == "china_direct" {
		geoSite := filepath.Join(options.RulesDir, "geosite-cn.srs")
		geoIP := filepath.Join(options.RulesDir, "geoip-cn.srs")
		for _, required := range []string{geoSite, geoIP} {
			if _, err := os.Stat(required); err != nil {
				return nil, fmt.Errorf("required rule set missing: %s", required)
			}
		}
		ruleSets = append(ruleSets,
			map[string]any{"type": "local", "tag": "geosite-cn", "format": "binary", "path": geoSite},
			map[string]any{"type": "local", "tag": "geoip-cn", "format": "binary", "path": geoIP},
		)
		routeRules = append(routeRules, map[string]any{
			"rule_set": []string{"geosite-cn", "geoip-cn"},
			"action":   "route",
			"outbound": "direct",
		})
	}
	route := map[string]any{
		"rules":                   routeRules,
		"final":                   finalOutbound,
		"auto_detect_interface":   true,
		"default_domain_resolver": "local-dns",
	}
	if len(ruleSets) > 0 {
		route["rule_set"] = ruleSets
	}

	config := map[string]any{
		"log": map[string]any{
			"disabled":  false,
			"level":     options.LogLevel,
			"output":    options.LogPath,
			"timestamp": true,
		},
		"dns": map[string]any{
			"servers":  []any{map[string]any{"type": "local", "tag": "local-dns"}},
			"final":    "local-dns",
			"strategy": "ipv4_only",
		},
		"inbounds":  inbounds,
		"outbounds": outbounds,
		"route":     route,
		"experimental": map[string]any{
			"cache_file": map[string]any{
				"enabled": true,
				"path":    filepath.Join(options.RuntimeDir, "cache.db"),
			},
		},
	}
	return config, nil
}

func contains(values []string, wanted string) bool {
	for _, value := range values {
		if value == wanted {
			return true
		}
	}
	return false
}
