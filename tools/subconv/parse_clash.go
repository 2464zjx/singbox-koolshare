package main

import (
	"fmt"
	"strings"
)

func parseClashProxyArray(items []any) ([]map[string]any, []string, bool) {
	capacity := len(items)
	if capacity > maxNodes {
		capacity = maxNodes
	}
	nodes := make([]map[string]any, 0, capacity)
	warnings := make([]string, 0)
	for index, item := range items {
		if index >= maxNodes {
			warnings = append(warnings, fmt.Sprintf("node limit %d reached; remaining proxies ignored", maxNodes))
			break
		}
		proxy, ok := item.(map[string]any)
		if !ok {
			warnings = append(warnings, fmt.Sprintf("proxy %d is not an object", index+1))
			continue
		}
		node, err := clashProxyToOutbound(proxy, index+1)
		if err != nil {
			warnings = append(warnings, fmt.Sprintf("proxy %d ignored: %v", index+1, err))
			continue
		}
		nodes = append(nodes, node)
	}
	return nodes, warnings, true
}

func clashProxyToOutbound(proxy map[string]any, index int) (map[string]any, error) {
	// Mihomo's `fingerprint` is a certificate SHA-256 pin, not a uTLS
	// fingerprint. sing-box's available pin is for the certificate public key,
	// so converting it would silently weaken verification.
	if stringValue(proxy, "fingerprint") != "" || stringValue(proxy, "certificate", "private-key", "private_key") != "" {
		return nil, fmt.Errorf("certificate pin or custom certificate is not safely convertible")
	}
	typeName := strings.ToLower(stringValue(proxy, "type"))
	switch typeName {
	case "ss":
		typeName = "shadowsocks"
	case "hy2":
		typeName = "hysteria2"
	case "socks5":
		typeName = "socks"
	}
	if !supportedOutboundTypes[typeName] {
		return nil, fmt.Errorf("unsupported proxy type")
	}
	server := stringValue(proxy, "server")
	port, validPort := strictPortValue(proxy, "port", "server-port", "server_port")
	if server == "" || !validPort {
		return nil, fmt.Errorf("invalid server or port")
	}
	node := map[string]any{
		"type":        typeName,
		"tag":         sanitizeTag(stringValue(proxy, "name"), fmt.Sprintf("%s-%d", typeName, index)),
		"server":      server,
		"server_port": port,
	}
	switch typeName {
	case "shadowsocks":
		node["method"] = stringValue(proxy, "cipher", "method")
		node["password"] = stringValue(proxy, "password")
		if plugin := stringValue(proxy, "plugin"); plugin != "" {
			node["plugin"] = plugin
			if opts := clashPluginOpts(mapValue(proxy, "plugin-opts", "plugin_opts")); opts != "" {
				node["plugin_opts"] = opts
			}
		}
	case "vmess":
		node["uuid"] = stringValue(proxy, "uuid")
		node["security"] = firstNonEmpty(stringValue(proxy, "cipher", "security"), "auto")
		node["alter_id"] = intValue(proxy, "alterId", "alter-id", "alter_id")
		if packet := stringValue(proxy, "packet-encoding", "packet_encoding"); packet != "" {
			node["packet_encoding"] = packet
		}
		transport, err := transportFromClash(proxy)
		if err != nil {
			return nil, err
		}
		if transport != nil {
			node["transport"] = transport
		}
		if tls := tlsFromMap(proxy, server, boolValue(proxy, "tls")); tls != nil {
			node["tls"] = tls
		}
	case "vless":
		node["uuid"] = stringValue(proxy, "uuid")
		if flow := stringValue(proxy, "flow"); flow != "" && flow != "none" {
			node["flow"] = flow
		}
		if packet := stringValue(proxy, "packet-encoding", "packet_encoding"); packet != "" {
			node["packet_encoding"] = packet
		}
		transport, err := transportFromClash(proxy)
		if err != nil {
			return nil, err
		}
		if transport != nil {
			node["transport"] = transport
		}
		if tls := tlsFromMap(proxy, server, boolValue(proxy, "tls") || mapValue(proxy, "reality-opts", "reality_opts") != nil); tls != nil {
			node["tls"] = tls
		}
	case "trojan":
		node["password"] = stringValue(proxy, "password")
		node["tls"] = tlsFromMap(proxy, server, true)
		transport, err := transportFromClash(proxy)
		if err != nil {
			return nil, err
		}
		if transport != nil {
			node["transport"] = transport
		}
	case "hysteria2":
		node["password"] = stringValue(proxy, "password", "auth", "auth-str")
		if username := stringValue(proxy, "username"); username != "" {
			node["password"] = username + ":" + stringValue(proxy, "password")
		}
		if ports := stringsFromAny(proxy["ports"]); len(ports) > 0 {
			node["server_ports"] = ports
			delete(node, "server_port")
		}
		if up, ok := parsePositiveMbps(stringValue(proxy, "up", "up-mbps", "up_mbps")); ok {
			node["up_mbps"] = up
		}
		if down, ok := parsePositiveMbps(stringValue(proxy, "down", "down-mbps", "down_mbps")); ok {
			node["down_mbps"] = down
		}
		if hop := durationWithDefaultSeconds(stringValue(proxy, "hop-interval", "hop_interval")); hop != "" {
			node["hop_interval"] = hop
		}
		if obfs := stringValue(proxy, "obfs"); obfs != "" && obfs != "none" {
			node["obfs"] = map[string]any{"type": obfs, "password": stringValue(proxy, "obfs-password", "obfs_password")}
		}
		node["tls"] = tlsFromMap(proxy, server, true)
	case "tuic":
		node["uuid"] = stringValue(proxy, "uuid")
		node["password"] = stringValue(proxy, "password")
		node["congestion_control"] = firstNonEmpty(stringValue(proxy, "congestion-controller", "congestion_control"), "cubic")
		node["udp_relay_mode"] = firstNonEmpty(stringValue(proxy, "udp-relay-mode", "udp_relay_mode"), "native")
		if boolValue(proxy, "reduce-rtt", "zero-rtt-handshake", "zero_rtt_handshake") {
			node["zero_rtt_handshake"] = true
		}
		node["tls"] = tlsFromMap(proxy, server, true)
	case "socks", "http":
		if username := stringValue(proxy, "username"); username != "" {
			node["username"] = username
		}
		if password := stringValue(proxy, "password"); password != "" {
			node["password"] = password
		}
		if typeName == "http" && boolValue(proxy, "tls") {
			node["tls"] = tlsFromMap(proxy, server, true)
		}
	case "anytls":
		node["password"] = stringValue(proxy, "password")
		node["tls"] = tlsFromMap(proxy, server, true)
	}
	return node, nil
}

func clashPluginOpts(opts map[string]any) string {
	if opts == nil {
		return ""
	}
	parts := make([]string, 0, len(opts))
	for _, key := range sortedKeys(opts) {
		value := opts[key]
		if flag, ok := value.(bool); ok {
			if flag {
				parts = append(parts, key)
			}
			continue
		}
		parts = append(parts, fmt.Sprintf("%s=%v", key, value))
	}
	return strings.Join(parts, ";")
}
