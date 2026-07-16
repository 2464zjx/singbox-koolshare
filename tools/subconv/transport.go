package main

import (
	"fmt"
	"net/url"
	"strconv"
	"strings"
)

func tlsFromQuery(q url.Values, server string) map[string]any {
	security := strings.ToLower(queryFirst(q, "security", "tls"))
	enabled := security == "tls" || security == "reality" || parseBool(security)
	if !enabled && queryFirst(q, "sni", "peer", "servername") == "" {
		return nil
	}
	tls := map[string]any{"enabled": true}
	serverName := queryFirst(q, "sni", "peer", "servername")
	if serverName == "" && netHostIsName(server) {
		serverName = server
	}
	if serverName != "" {
		tls["server_name"] = serverName
	}
	if parseBool(queryFirst(q, "insecure", "allowInsecure", "allow_insecure", "skip-cert-verify")) {
		tls["insecure"] = true
	}
	if alpn := splitList(queryFirst(q, "alpn")); len(alpn) > 0 {
		tls["alpn"] = alpn
	}
	if fp := queryFirst(q, "fp", "fingerprint", "client-fingerprint"); fp != "" && fp != "none" {
		tls["utls"] = map[string]any{"enabled": true, "fingerprint": fp}
	}
	if security == "reality" {
		publicKey := queryFirst(q, "pbk", "public-key", "public_key")
		shortID := queryFirst(q, "sid", "short-id", "short_id")
		reality := map[string]any{"enabled": true}
		if publicKey != "" {
			reality["public_key"] = publicKey
		}
		if shortID != "" {
			reality["short_id"] = shortID
		}
		tls["reality"] = reality
	}
	return tls
}

func tlsFromMap(m map[string]any, server string, required bool) map[string]any {
	enabled := required || boolValue(m, "tls") || strings.EqualFold(stringValue(m, "security"), "tls") || strings.EqualFold(stringValue(m, "security"), "reality")
	if !enabled {
		return nil
	}
	tls := map[string]any{"enabled": true}
	serverName := stringValue(m, "servername", "server-name", "sni", "peer")
	if serverName == "" && netHostIsName(server) {
		serverName = server
	}
	if serverName != "" {
		tls["server_name"] = serverName
	}
	if boolValue(m, "skip-cert-verify", "allow-insecure", "insecure") {
		tls["insecure"] = true
	}
	if raw, ok := m["alpn"].([]any); ok {
		values := make([]string, 0, len(raw))
		for _, item := range raw {
			if s, ok := item.(string); ok && s != "" {
				values = append(values, s)
			}
		}
		if len(values) > 0 {
			tls["alpn"] = values
		}
	} else if values := splitList(stringValue(m, "alpn")); len(values) > 0 {
		tls["alpn"] = values
	}
	if boolValue(m, "disable-sni", "disable_sni") {
		tls["disable_sni"] = true
	}
	if fp := stringValue(m, "client-fingerprint", "client_fingerprint"); fp != "" && fp != "none" {
		tls["utls"] = map[string]any{"enabled": true, "fingerprint": fp}
	}
	realityOpts := mapValue(m, "reality-opts", "reality_opts")
	if realityOpts != nil || strings.EqualFold(stringValue(m, "security"), "reality") {
		publicKey := stringValue(realityOpts, "public-key", "public_key", "pbk")
		shortID := stringValue(realityOpts, "short-id", "short_id", "sid")
		reality := map[string]any{"enabled": true}
		if publicKey != "" {
			reality["public_key"] = publicKey
		}
		if shortID != "" {
			reality["short_id"] = shortID
		}
		tls["reality"] = reality
	}
	return tls
}

func transportFromQuery(q url.Values) (map[string]any, error) {
	typeName := strings.ToLower(queryFirst(q, "type", "net", "network"))
	if typeName == "" || typeName == "tcp" || typeName == "none" {
		if strings.EqualFold(queryFirst(q, "headerType", "header_type"), "http") {
			typeName = "http"
		} else {
			return nil, nil
		}
	}
	switch typeName {
	case "ws", "websocket":
		transport := map[string]any{"type": "ws"}
		if path := queryFirst(q, "path"); path != "" {
			transport["path"] = path
		}
		if host := queryFirst(q, "host"); host != "" {
			transport["headers"] = map[string]any{"Host": host}
		}
		if early := queryFirst(q, "ed", "early_data"); early != "" {
			if value, err := parsePortLikeInt(early); err == nil && value > 0 {
				transport["max_early_data"] = value
				transport["early_data_header_name"] = "Sec-WebSocket-Protocol"
			}
		}
		return transport, nil
	case "grpc":
		transport := map[string]any{"type": "grpc"}
		if service := queryFirst(q, "serviceName", "service_name", "grpc-service-name"); service != "" {
			transport["service_name"] = service
		}
		return transport, nil
	case "http", "h2":
		transport := map[string]any{"type": "http"}
		if path := queryFirst(q, "path"); path != "" {
			transport["path"] = path
		}
		if hosts := splitList(queryFirst(q, "host")); len(hosts) > 0 {
			transport["host"] = hosts
		}
		return transport, nil
	case "httpupgrade":
		transport := map[string]any{"type": "httpupgrade"}
		if path := queryFirst(q, "path"); path != "" {
			transport["path"] = path
		}
		if host := queryFirst(q, "host"); host != "" {
			transport["host"] = host
		}
		return transport, nil
	case "quic":
		return map[string]any{"type": "quic"}, nil
	case "xhttp", "splithttp", "kcp", "mkcp":
		return nil, fmt.Errorf("transport is not supported by official sing-box")
	default:
		return nil, fmt.Errorf("unknown transport")
	}
}

func transportFromClash(m map[string]any) (map[string]any, error) {
	typeName := strings.ToLower(stringValue(m, "network"))
	if typeName == "" || typeName == "tcp" {
		return nil, nil
	}
	switch typeName {
	case "ws", "websocket":
		opts := mapValue(m, "ws-opts", "ws_opts")
		transport := map[string]any{"type": "ws"}
		if path := stringValue(opts, "path"); path != "" {
			transport["path"] = path
		}
		if headers := mapValue(opts, "headers"); headers != nil {
			clean := make(map[string]any)
			for _, key := range sortedKeys(headers) {
				clean[key] = fmt.Sprint(headers[key])
			}
			if len(clean) > 0 {
				transport["headers"] = clean
			}
		}
		if early := intValue(opts, "max-early-data", "max_early_data"); early > 0 {
			transport["max_early_data"] = early
			transport["early_data_header_name"] = stringValue(opts, "early-data-header-name", "early_data_header_name")
		}
		return transport, nil
	case "grpc":
		opts := mapValue(m, "grpc-opts", "grpc_opts")
		transport := map[string]any{"type": "grpc"}
		if service := stringValue(opts, "grpc-service-name", "service-name", "service_name"); service != "" {
			transport["service_name"] = service
		}
		return transport, nil
	case "http", "h2":
		opts := mapValue(m, "http-opts", "http_opts")
		transport := map[string]any{"type": "http"}
		if path := firstStringFromAny(opts["path"]); path != "" {
			transport["path"] = path
		}
		if hosts := stringsFromAny(opts["host"]); len(hosts) > 0 {
			transport["host"] = hosts
		}
		return transport, nil
	case "httpupgrade":
		opts := mapValue(m, "httpupgrade-opts", "httpupgrade_opts")
		transport := map[string]any{"type": "httpupgrade"}
		if path := stringValue(opts, "path"); path != "" {
			transport["path"] = path
		}
		if host := stringValue(opts, "host"); host != "" {
			transport["host"] = host
		}
		return transport, nil
	default:
		return nil, fmt.Errorf("unsupported Clash transport")
	}
}

func netHostIsName(host string) bool {
	return strings.ContainsAny(host, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
}

func parsePortLikeInt(value string) (int, error) {
	return strconv.Atoi(strings.TrimSpace(value))
}

func stringsFromAny(value any) []string {
	switch x := value.(type) {
	case []string:
		result := make([]string, 0, len(x))
		for _, item := range x {
			if item = strings.TrimSpace(item); item != "" {
				result = append(result, item)
			}
		}
		return result
	case []any:
		result := make([]string, 0, len(x))
		for _, item := range x {
			if s := strings.TrimSpace(fmt.Sprint(item)); s != "" {
				result = append(result, s)
			}
		}
		return result
	case string:
		return splitList(x)
	default:
		return nil
	}
}

func firstStringFromAny(value any) string {
	values := stringsFromAny(value)
	if len(values) > 0 {
		return values[0]
	}
	return ""
}
