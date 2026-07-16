package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"strings"
)

func parseURI(raw string) (map[string]any, error) {
	lower := strings.ToLower(raw)
	var node map[string]any
	var err error
	switch {
	case strings.HasPrefix(lower, "ss://"):
		node, err = parseSSURI(raw)
	case strings.HasPrefix(lower, "vmess://"):
		node, err = parseVMessURI(raw)
	case strings.HasPrefix(lower, "vless://"):
		node, err = parseVLESSURI(raw)
	case strings.HasPrefix(lower, "trojan://"):
		node, err = parseTrojanURI(raw)
	case strings.HasPrefix(lower, "hysteria2://") || strings.HasPrefix(lower, "hy2://"):
		node, err = parseHysteria2URI(raw)
	case strings.HasPrefix(lower, "tuic://"):
		node, err = parseTUICURI(raw)
	case strings.HasPrefix(lower, "socks://") || strings.HasPrefix(lower, "socks5://"):
		node, err = parseSimpleProxyURI(raw, "socks")
	case strings.HasPrefix(lower, "http://") || strings.HasPrefix(lower, "https://"):
		node, err = parseSimpleProxyURI(raw, "http")
	case strings.HasPrefix(lower, "anytls://"):
		node, err = parseAnyTLSURI(raw)
	default:
		return nil, fmt.Errorf("unsupported URI scheme")
	}
	if err != nil {
		return nil, err
	}
	typeName := strings.ToLower(stringValue(node, "type"))
	hasPortRange := typeName == "hysteria2" && len(stringsFromAny(node["server_ports"])) > 0
	port := intValue(node, "server_port")
	if !hasPortRange && (port < 1 || port > 65535) {
		return nil, fmt.Errorf("missing or invalid server port")
	}
	if err := validateOutboundNode(node, typeName); err != nil {
		return nil, err
	}
	return node, nil
}

func parseSSURI(raw string) (map[string]any, error) {
	mainPart := raw[len("ss://"):]
	fragment := ""
	if index := strings.Index(mainPart, "#"); index >= 0 {
		fragment = mainPart[index+1:]
		mainPart = mainPart[:index]
	}
	queryText := ""
	if index := strings.Index(mainPart, "?"); index >= 0 {
		queryText = mainPart[index+1:]
		mainPart = mainPart[:index]
	}
	q, _ := url.ParseQuery(queryText)
	var credential, endpoint string
	if at := strings.LastIndex(mainPart, "@"); at >= 0 {
		credential = mainPart[:at]
		endpoint = mainPart[at+1:]
	} else {
		decoded, err := decodeBase64TextLimit(mainPart, maxDecodedURISize)
		if err != nil {
			return nil, fmt.Errorf("invalid Shadowsocks base64")
		}
		decodedText := string(decoded)
		at := strings.LastIndex(decodedText, "@")
		if at < 0 {
			return nil, fmt.Errorf("missing Shadowsocks endpoint")
		}
		credential = decodedText[:at]
		endpoint = decodedText[at+1:]
	}
	credential, _ = url.PathUnescape(credential)
	if !strings.Contains(credential, ":") {
		decoded, err := decodeBase64TextLimit(credential, maxDecodedURISize)
		if err != nil {
			return nil, fmt.Errorf("invalid Shadowsocks credential")
		}
		credential = string(decoded)
	}
	method, password, ok := strings.Cut(credential, ":")
	if !ok || method == "" {
		return nil, fmt.Errorf("invalid Shadowsocks method/password")
	}
	endpoint = strings.TrimSuffix(endpoint, "/")
	host, port, err := splitHostPort(endpoint)
	if err != nil {
		return nil, fmt.Errorf("invalid Shadowsocks endpoint")
	}
	node := map[string]any{
		"type":        "shadowsocks",
		"tag":         sanitizeTag(fragment, "shadowsocks"),
		"server":      host,
		"server_port": port,
		"method":      method,
		"password":    password,
	}
	if plugin := queryFirst(q, "plugin"); plugin != "" {
		parts := strings.SplitN(plugin, ";", 2)
		node["plugin"] = parts[0]
		if len(parts) == 2 {
			node["plugin_opts"] = parts[1]
		}
	}
	return node, nil
}

func parseVMessURI(raw string) (map[string]any, error) {
	payload := strings.TrimSpace(raw[len("vmess://"):])
	if index := strings.IndexAny(payload, "#?"); index >= 0 {
		payload = payload[:index]
	}
	decoded, err := decodeBase64TextLimit(payload, maxDecodedURISize)
	if err != nil {
		return nil, fmt.Errorf("invalid VMess base64")
	}
	if err := validateJSONBudget(decoded); err != nil {
		return nil, fmt.Errorf("invalid or over-complex VMess JSON")
	}
	var vm map[string]any
	decoder := json.NewDecoder(strings.NewReader(string(decoded)))
	decoder.UseNumber()
	if err := decoder.Decode(&vm); err != nil {
		return nil, fmt.Errorf("invalid VMess JSON")
	}
	var trailing any
	if err := decoder.Decode(&trailing); err != io.EOF {
		return nil, fmt.Errorf("invalid VMess JSON")
	}
	port, _ := strictPortValue(vm, "port")
	node := map[string]any{
		"type":        "vmess",
		"tag":         sanitizeTag(stringValue(vm, "ps", "name"), "vmess"),
		"server":      stringValue(vm, "add", "server"),
		"server_port": port,
		"uuid":        stringValue(vm, "id", "uuid"),
		"security":    stringValue(vm, "scy", "security"),
		"alter_id":    intValue(vm, "aid", "alterId", "alter_id"),
	}
	if node["security"] == "" {
		node["security"] = "auto"
	}
	q := make(url.Values)
	copyQueryValue(q, "type", stringValue(vm, "net", "network"))
	copyQueryValue(q, "host", stringValue(vm, "host"))
	copyQueryValue(q, "path", stringValue(vm, "path"))
	copyQueryValue(q, "serviceName", stringValue(vm, "serviceName", "service_name"))
	if strings.EqualFold(stringValue(vm, "net", "network"), "grpc") && q.Get("serviceName") == "" {
		copyQueryValue(q, "serviceName", stringValue(vm, "path"))
	}
	copyQueryValue(q, "headerType", stringValue(vm, "type"))
	transport, err := transportFromQuery(q)
	if err != nil {
		return nil, err
	}
	if transport != nil {
		node["transport"] = transport
	}
	if strings.EqualFold(stringValue(vm, "tls"), "tls") || boolValue(vm, "tls") {
		tlsQ := make(url.Values)
		tlsQ.Set("security", "tls")
		copyQueryValue(tlsQ, "sni", stringValue(vm, "sni", "serverName"))
		copyQueryValue(tlsQ, "alpn", stringValue(vm, "alpn"))
		copyQueryValue(tlsQ, "fp", stringValue(vm, "fp"))
		copyQueryValue(tlsQ, "insecure", stringValue(vm, "allowInsecure", "allow_insecure", "insecure"))
		node["tls"] = tlsFromQuery(tlsQ, stringValue(vm, "add", "server"))
	}
	return node, nil
}

func parseVLESSURI(raw string) (map[string]any, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return nil, fmt.Errorf("invalid VLESS URI")
	}
	port, err := parsePort(u.Port())
	if err != nil {
		return nil, err
	}
	if u.User == nil || u.User.Username() == "" {
		return nil, fmt.Errorf("missing VLESS UUID")
	}
	node := map[string]any{
		"type":        "vless",
		"tag":         sanitizeTag(u.Fragment, "vless"),
		"server":      u.Hostname(),
		"server_port": port,
		"uuid":        u.User.Username(),
	}
	q := u.Query()
	if flow := queryFirst(q, "flow"); flow != "" && flow != "none" {
		node["flow"] = flow
	}
	if packetEncoding := queryFirst(q, "packetEncoding", "packet_encoding"); packetEncoding != "" {
		node["packet_encoding"] = packetEncoding
	}
	if tls := tlsFromQuery(q, u.Hostname()); tls != nil {
		node["tls"] = tls
	}
	transport, err := transportFromQuery(q)
	if err != nil {
		return nil, err
	}
	if transport != nil {
		node["transport"] = transport
	}
	return node, nil
}

func parseTrojanURI(raw string) (map[string]any, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return nil, fmt.Errorf("invalid Trojan URI")
	}
	port, err := parsePort(u.Port())
	if err != nil {
		return nil, err
	}
	node := map[string]any{
		"type":        "trojan",
		"tag":         sanitizeTag(u.Fragment, "trojan"),
		"server":      u.Hostname(),
		"server_port": port,
		"password":    urlUserSecret(u),
	}
	q := u.Query()
	if q.Get("security") == "" {
		q.Set("security", "tls")
	}
	if tls := tlsFromQuery(q, u.Hostname()); tls != nil {
		node["tls"] = tls
	}
	transport, err := transportFromQuery(q)
	if err != nil {
		return nil, err
	}
	if transport != nil {
		node["transport"] = transport
	}
	return node, nil
}

func parseHysteria2URI(raw string) (map[string]any, error) {
	parseable, authorityPorts, err := normalizeHysteria2Authority(raw)
	if err != nil {
		return nil, fmt.Errorf("invalid Hysteria2 URI")
	}
	u, err := url.Parse(parseable)
	if err != nil {
		return nil, fmt.Errorf("invalid Hysteria2 URI")
	}
	port := 443
	if u.Port() != "" {
		port, err = parsePort(u.Port())
		if err != nil {
			return nil, fmt.Errorf("invalid Hysteria2 port")
		}
	}
	q := u.Query()
	if queryFirst(q, "pinSHA256", "pcs", "ech") != "" {
		return nil, fmt.Errorf("Hysteria2 certificate pin or ECH is not safely convertible")
	}
	node := map[string]any{
		"type":        "hysteria2",
		"tag":         sanitizeTag(u.Fragment, "hysteria2"),
		"server":      u.Hostname(),
		"server_port": port,
		"password":    urlUserSecret(u),
	}
	portSpec := authorityPorts
	if querySpec := queryFirst(q, "ports", "server_ports", "mport"); querySpec != "" {
		portSpec = querySpec
	}
	if ports, err := normalizeHysteria2PortList(portSpec); err != nil {
		return nil, fmt.Errorf("invalid Hysteria2 port range")
	} else if len(ports) > 0 {
		node["server_ports"] = ports
		delete(node, "server_port")
	}
	if hop := queryFirst(q, "hop-interval", "hop_interval"); hop != "" {
		node["hop_interval"] = durationWithDefaultSeconds(hop)
	}
	if up := queryFirst(q, "upmbps", "up_mbps"); up != "" {
		if value, ok := parsePositiveMbps(up); ok {
			node["up_mbps"] = value
		}
	}
	if down := queryFirst(q, "downmbps", "down_mbps"); down != "" {
		if value, ok := parsePositiveMbps(down); ok {
			node["down_mbps"] = value
		}
	}
	if obfs := queryFirst(q, "obfs"); obfs != "" && obfs != "none" {
		node["obfs"] = map[string]any{
			"type":     obfs,
			"password": queryFirst(q, "obfs-password", "obfs_password"),
		}
	}
	q.Set("security", "tls")
	node["tls"] = tlsFromQuery(q, u.Hostname())
	return node, nil
}

// The official Hysteria2 URI permits a multi-port authority such as
// host:123,5000-6000. net/url intentionally rejects that as a normal URL port,
// so parse using the first port and retain the full list for sing-box.
func normalizeHysteria2Authority(raw string) (string, string, error) {
	schemeEnd := strings.Index(raw, "://")
	if schemeEnd < 0 {
		return "", "", fmt.Errorf("missing scheme")
	}
	authorityStart := schemeEnd + 3
	remainder := raw[authorityStart:]
	authorityLength := len(remainder)
	if index := strings.IndexAny(remainder, "/?#"); index >= 0 {
		authorityLength = index
	}
	authority := remainder[:authorityLength]
	hostPortStart := 0
	if at := strings.LastIndex(authority, "@"); at >= 0 {
		hostPortStart = at + 1
	}
	hostPort := authority[hostPortStart:]
	if hostPort == "" || strings.HasPrefix(hostPort, "[") {
		return raw, "", nil
	}
	colon := strings.LastIndex(hostPort, ":")
	if colon < 0 {
		return raw, "", nil
	}
	portSpec := hostPort[colon+1:]
	if !strings.ContainsAny(portSpec, ",-:") {
		return raw, "", nil
	}
	ports, err := normalizeHysteria2PortList(portSpec)
	if err != nil || len(ports) == 0 {
		return "", "", fmt.Errorf("invalid port list")
	}
	firstPort := strings.SplitN(ports[0], ":", 2)[0]
	normalizedAuthority := authority[:hostPortStart] + hostPort[:colon+1] + firstPort
	normalized := raw[:authorityStart] + normalizedAuthority + remainder[authorityLength:]
	return normalized, portSpec, nil
}

func normalizeHysteria2PortList(value string) ([]string, error) {
	if strings.TrimSpace(value) == "" {
		return nil, nil
	}
	items := strings.FieldsFunc(value, func(r rune) bool { return r == ',' || r == '|' || r == ';' })
	result := make([]string, 0, len(items))
	for _, item := range items {
		item = strings.TrimSpace(item)
		separator := ""
		if strings.Contains(item, ":") {
			separator = ":"
		} else if strings.Contains(item, "-") {
			separator = "-"
		}
		if separator == "" {
			port, err := parsePort(item)
			if err != nil {
				return nil, err
			}
			// sing-box's server_ports field is a list of ranges; represent an
			// individual port as a one-element range.
			result = append(result, fmt.Sprintf("%d:%d", port, port))
			continue
		}
		bounds := strings.Split(item, separator)
		if len(bounds) != 2 {
			return nil, fmt.Errorf("invalid port range")
		}
		start, err := parsePort(bounds[0])
		if err != nil {
			return nil, err
		}
		end, err := parsePort(bounds[1])
		if err != nil || end < start {
			return nil, fmt.Errorf("invalid port range")
		}
		result = append(result, fmt.Sprintf("%d:%d", start, end))
	}
	return result, nil
}

func parseTUICURI(raw string) (map[string]any, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return nil, fmt.Errorf("invalid TUIC URI")
	}
	port, err := parsePort(u.Port())
	if err != nil {
		return nil, err
	}
	if u.User == nil || u.User.Username() == "" {
		return nil, fmt.Errorf("missing TUIC UUID")
	}
	password, _ := u.User.Password()
	q := u.Query()
	node := map[string]any{
		"type":               "tuic",
		"tag":                sanitizeTag(u.Fragment, "tuic"),
		"server":             u.Hostname(),
		"server_port":        port,
		"uuid":               u.User.Username(),
		"password":           password,
		"congestion_control": firstNonEmpty(queryFirst(q, "congestion_control", "congestion-controller"), "cubic"),
		"udp_relay_mode":     firstNonEmpty(queryFirst(q, "udp_relay_mode", "udp-relay-mode"), "native"),
	}
	if parseBool(queryFirst(q, "zero_rtt_handshake", "reduce-rtt")) {
		node["zero_rtt_handshake"] = true
	}
	q.Set("security", "tls")
	node["tls"] = tlsFromQuery(q, u.Hostname())
	return node, nil
}

func parseSimpleProxyURI(raw, typeName string) (map[string]any, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return nil, fmt.Errorf("invalid proxy URI")
	}
	port, err := parsePort(u.Port())
	if err != nil {
		return nil, err
	}
	node := map[string]any{
		"type":        typeName,
		"tag":         sanitizeTag(u.Fragment, typeName),
		"server":      u.Hostname(),
		"server_port": port,
	}
	if u.User != nil {
		node["username"] = u.User.Username()
		if password, ok := u.User.Password(); ok {
			node["password"] = password
		}
	}
	if strings.EqualFold(u.Scheme, "https") {
		q := u.Query()
		q.Set("security", "tls")
		node["tls"] = tlsFromQuery(q, u.Hostname())
	}
	return node, nil
}

func parseAnyTLSURI(raw string) (map[string]any, error) {
	u, err := url.Parse(raw)
	if err != nil {
		return nil, fmt.Errorf("invalid AnyTLS URI")
	}
	port, err := parsePort(u.Port())
	if err != nil {
		return nil, err
	}
	q := u.Query()
	q.Set("security", "tls")
	return map[string]any{
		"type":        "anytls",
		"tag":         sanitizeTag(u.Fragment, "anytls"),
		"server":      u.Hostname(),
		"server_port": port,
		"password":    urlUserSecret(u),
		"tls":         tlsFromQuery(q, u.Hostname()),
	}, nil
}

func copyQueryValue(q url.Values, key, value string) {
	if value != "" {
		q.Set(key, value)
	}
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}
