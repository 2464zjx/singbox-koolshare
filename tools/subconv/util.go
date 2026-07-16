package main

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
)

var unsafeTagChars = regexp.MustCompile(`[^\pL\pN._()\-+ ]+`)

func readLimited(path string) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	r := io.LimitReader(f, maxInputSize+1)
	b, err := io.ReadAll(r)
	if err != nil {
		return nil, err
	}
	if len(b) > maxInputSize {
		return nil, fmt.Errorf("input %s exceeds %d bytes", path, maxInputSize)
	}
	return b, nil
}

func writeJSON(path string, value any) error {
	b, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	b = append(b, '\n')
	if path == "-" {
		_, err = os.Stdout.Write(b)
		return err
	}

	// Status requests from several WebUI tabs may regenerate the same public
	// node list concurrently. A fixed "path.tmp" lets writers truncate and
	// rename one another's temporary file. Give every writer an exclusive file
	// in the destination directory, then atomically replace the destination.
	// CreateTemp uses mode 0600; Chmod makes that invariant explicit on Unix.
	dir := filepath.Dir(path)
	base := filepath.Base(path)
	tmp, err := os.CreateTemp(dir, "."+base+".tmp-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	committed := false
	defer func() {
		_ = tmp.Close()
		if !committed {
			_ = os.Remove(tmpName)
		}
	}()

	if err := tmp.Chmod(0o600); err != nil {
		return err
	}
	written, err := tmp.Write(b)
	if err != nil {
		return err
	}
	if written != len(b) {
		return io.ErrShortWrite
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	// The files are generated in tmpfs or are candidates copied transactionally
	// by the shell layer, so fsync on every status poll would add cost without
	// strengthening the shell transaction. Close-before-rename is sufficient
	// for complete, atomically visible JSON.
	var renameErr error
	for attempt := 0; attempt < 100; attempt++ {
		renameErr = os.Rename(tmpName, path)
		if renameErr == nil {
			committed = true
			return nil
		}
		// Windows readers can briefly deny replacement of an open destination.
		// Unix normally succeeds on the first attempt. Never delete the current
		// destination as a fallback: that would create a non-atomic visibility gap.
		time.Sleep(time.Millisecond)
	}
	return renameErr
}

func decodeBase64Text(value string) ([]byte, error) {
	return decodeBase64TextLimit(value, maxInputSize)
}

func decodeBase64TextLimit(value string, maxDecoded int) ([]byte, error) {
	clean := strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return -1
		}
		return r
	}, value)
	if clean == "" {
		return nil, errors.New("empty base64 value")
	}
	encodings := []*base64.Encoding{
		base64.StdEncoding,
		base64.RawStdEncoding,
		base64.URLEncoding,
		base64.RawURLEncoding,
	}
	var last error
	for _, enc := range encodings {
		if enc.DecodedLen(len(clean)) > maxDecoded+2 {
			last = errors.New("base64 value exceeds size limit")
			continue
		}
		decoded, err := enc.DecodeString(clean)
		if err == nil && len(decoded) <= maxDecoded {
			return decoded, nil
		}
		if err == nil {
			err = errors.New("base64 value exceeds size limit")
		}
		last = err
	}
	return nil, last
}

func maybeDecodeSubscription(raw []byte) []byte {
	trimmed := strings.TrimSpace(strings.TrimPrefix(string(raw), "\ufeff"))
	if trimmed == "" || strings.Contains(trimmed, "://") || strings.HasPrefix(trimmed, "{") || strings.HasPrefix(trimmed, "[") || strings.Contains(trimmed, "proxies:") {
		return []byte(trimmed)
	}
	decoded, err := decodeBase64Text(trimmed)
	if err != nil {
		return []byte(trimmed)
	}
	s := strings.TrimSpace(string(decoded))
	if strings.Contains(s, "://") || strings.HasPrefix(s, "{") || strings.HasPrefix(s, "[") || strings.Contains(s, "proxies:") {
		return []byte(s)
	}
	return []byte(trimmed)
}

func stringValue(m map[string]any, keys ...string) string {
	for _, key := range keys {
		v, ok := m[key]
		if !ok || v == nil {
			continue
		}
		switch x := v.(type) {
		case string:
			if strings.TrimSpace(x) != "" {
				return strings.TrimSpace(x)
			}
		case json.Number:
			return x.String()
		case float64:
			return strconv.FormatFloat(x, 'f', -1, 64)
		case int:
			return strconv.Itoa(x)
		case int64:
			return strconv.FormatInt(x, 10)
		}
	}
	return ""
}

func intValue(m map[string]any, keys ...string) int {
	for _, key := range keys {
		v, ok := m[key]
		if !ok || v == nil {
			continue
		}
		switch x := v.(type) {
		case int:
			return x
		case int64:
			return int(x)
		case float64:
			return int(x)
		case json.Number:
			i, _ := strconv.Atoi(x.String())
			return i
		case string:
			i, _ := strconv.Atoi(strings.TrimSpace(x))
			return i
		}
	}
	return 0
}

func strictPortValue(m map[string]any, keys ...string) (int, bool) {
	for _, key := range keys {
		value, ok := m[key]
		if !ok || value == nil {
			continue
		}
		var port int
		switch x := value.(type) {
		case int:
			port = x
		case int64:
			port = int(x)
			if int64(port) != x {
				return 0, false
			}
		case float64:
			if x < 1 || x > 65535 || x != float64(int(x)) {
				return 0, false
			}
			port = int(x)
		case json.Number:
			parsed, err := strconv.ParseInt(x.String(), 10, 32)
			if err != nil {
				return 0, false
			}
			port = int(parsed)
		case string:
			parsed, err := strconv.Atoi(strings.TrimSpace(x))
			if err != nil {
				return 0, false
			}
			port = parsed
		default:
			return 0, false
		}
		return port, port >= 1 && port <= 65535
	}
	return 0, false
}

func boolValue(m map[string]any, keys ...string) bool {
	for _, key := range keys {
		v, ok := m[key]
		if !ok || v == nil {
			continue
		}
		switch x := v.(type) {
		case bool:
			return x
		case string:
			return parseBool(x)
		case float64:
			return x != 0
		case int:
			return x != 0
		}
	}
	return false
}

func mapValue(m map[string]any, keys ...string) map[string]any {
	for _, key := range keys {
		if value, ok := m[key].(map[string]any); ok {
			return value
		}
	}
	return nil
}

func parseBool(s string) bool {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "1", "true", "yes", "on", "enable", "enabled":
		return true
	default:
		return false
	}
}

func parsePort(s string) (int, error) {
	p, err := strconv.Atoi(strings.TrimSpace(s))
	if err != nil || p < 1 || p > 65535 {
		return 0, fmt.Errorf("invalid port")
	}
	return p, nil
}

func parsePositiveMbps(value string) (int, bool) {
	value = strings.ToLower(strings.TrimSpace(value))
	for _, suffix := range []string{"mbps", "mb/s", "m"} {
		if strings.HasSuffix(value, suffix) {
			value = strings.TrimSpace(strings.TrimSuffix(value, suffix))
			break
		}
	}
	n, err := strconv.Atoi(value)
	return n, err == nil && n > 0
}

func durationWithDefaultSeconds(value string) string {
	value = strings.TrimSpace(value)
	if n, err := strconv.Atoi(value); err == nil && n > 0 {
		return strconv.Itoa(n) + "s"
	}
	return value
}

func splitHostPort(value string) (string, int, error) {
	host, portText, err := net.SplitHostPort(value)
	if err != nil {
		return "", 0, err
	}
	port, err := parsePort(portText)
	return strings.Trim(host, "[]"), port, err
}

func splitList(value string) []string {
	if strings.TrimSpace(value) == "" {
		return nil
	}
	fields := strings.FieldsFunc(value, func(r rune) bool {
		return r == ',' || r == '|' || r == ';'
	})
	result := make([]string, 0, len(fields))
	for _, item := range fields {
		item = strings.TrimSpace(item)
		if item != "" {
			result = append(result, item)
		}
	}
	return result
}

func queryFirst(q url.Values, keys ...string) string {
	for _, key := range keys {
		if value := strings.TrimSpace(q.Get(key)); value != "" {
			return value
		}
	}
	return ""
}

func sanitizeTag(value, fallback string) string {
	// Tags are URL fragments in share links. PathUnescape preserves a literal
	// plus sign, while QueryUnescape would silently turn it into a space.
	value, _ = url.PathUnescape(value)
	value = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, strings.TrimSpace(value))
	value = unsafeTagChars.ReplaceAllString(value, "_")
	value = strings.Trim(value, " ._-")
	if value == "" {
		value = fallback
	}
	runes := []rune(value)
	if len(runes) > 64 {
		value = string(runes[:64])
	}
	return value
}

var reservedOutboundTags = map[string]bool{
	"auto": true, "proxy": true, "direct": true, "block": true,
	"redirect-in": true, "tproxy-in": true, "local-dns": true,
	"geosite-cn": true, "geoip-cn": true,
}

// sanitizeOutboundNode keeps subscription data declarative. In particular,
// imported sing-box JSON must not be able to inject dialer options such as
// routing_mark, bind_interface, netns, detour or protect_path into the router.
// The allow-list covers the protocol fields this converter promises to import.
func sanitizeOutboundNode(node map[string]any, typeName string) map[string]any {
	allowed := []string{"type", "tag", "server", "server_port"}
	switch typeName {
	case "shadowsocks":
		allowed = append(allowed, "method", "password", "plugin", "plugin_opts", "network", "udp_over_tcp", "multiplex")
	case "vmess":
		allowed = append(allowed, "uuid", "security", "alter_id", "global_padding", "authenticated_length", "network", "packet_encoding", "tls", "transport", "multiplex")
	case "vless":
		allowed = append(allowed, "uuid", "flow", "network", "packet_encoding", "tls", "transport", "multiplex")
	case "trojan":
		allowed = append(allowed, "password", "network", "tls", "transport", "multiplex")
	case "hysteria2":
		allowed = append(allowed, "server_ports", "hop_interval", "up_mbps", "down_mbps", "obfs", "password", "network", "tls")
	case "tuic":
		allowed = append(allowed, "uuid", "password", "congestion_control", "udp_relay_mode", "udp_over_stream", "zero_rtt_handshake", "heartbeat", "network", "tls")
	case "socks":
		allowed = append(allowed, "version", "username", "password", "network", "udp_over_tcp")
	case "http":
		allowed = append(allowed, "username", "password", "tls", "path", "headers")
	case "anytls":
		allowed = append(allowed, "password", "idle_session_check_interval", "idle_session_timeout", "min_idle_session", "tls")
	}
	clean := copyAllowedMap(node, allowed...)
	if tls := mapValue(clean, "tls"); tls != nil {
		clean["tls"] = sanitizeTLS(tls)
	}
	if transport := mapValue(clean, "transport"); transport != nil {
		clean["transport"] = copyAllowedMap(transport,
			"type", "host", "path", "method", "headers", "idle_timeout", "ping_timeout",
			"max_early_data", "early_data_header_name", "service_name", "permit_without_stream")
	}
	if mux := mapValue(clean, "multiplex"); mux != nil {
		clean["multiplex"] = copyAllowedMap(mux, "enabled", "protocol", "max_connections", "min_streams", "max_streams", "padding", "brutal")
	}
	if obfs := mapValue(clean, "obfs"); obfs != nil {
		clean["obfs"] = copyAllowedMap(obfs, "type", "password")
	}
	if udpOverTCP := mapValue(clean, "udp_over_tcp"); udpOverTCP != nil {
		clean["udp_over_tcp"] = copyAllowedMap(udpOverTCP, "enabled", "version")
	}
	return clean
}

func sanitizeTLS(tls map[string]any) map[string]any {
	clean := copyAllowedMap(tls,
		"enabled", "disable_sni", "server_name", "insecure", "alpn", "min_version", "max_version",
		"cipher_suites", "curve_preferences", "certificate", "certificate_public_key_sha256",
		"fragment", "fragment_fallback_delay", "record_fragment", "utls", "reality", "ech")
	if utls := mapValue(clean, "utls"); utls != nil {
		clean["utls"] = copyAllowedMap(utls, "enabled", "fingerprint")
	}
	if reality := mapValue(clean, "reality"); reality != nil {
		clean["reality"] = copyAllowedMap(reality, "enabled", "public_key", "short_id")
	}
	if ech := mapValue(clean, "ech"); ech != nil {
		clean["ech"] = copyAllowedMap(ech, "enabled", "config", "query_server_name")
	}
	return clean
}

func copyAllowedMap(source map[string]any, keys ...string) map[string]any {
	result := make(map[string]any, len(keys))
	for _, key := range keys {
		if value, ok := source[key]; ok {
			result[key] = value
		}
	}
	return result
}

func validateOutboundNode(node map[string]any, typeName string) error {
	server := stringValue(node, "server")
	if server == "" || len(server) > 253 || strings.ContainsAny(server, " \t\r\n/@\\?#[]") || strings.ContainsRune(server, '\x00') {
		return fmt.Errorf("missing or invalid server")
	}
	if ip := net.ParseIP(server); ip != nil && ip.To4() == nil {
		return fmt.Errorf("IPv6 server address is not allowed")
	}
	if strings.Contains(server, ":") {
		return fmt.Errorf("invalid server address")
	}

	require := func(key string) error {
		if stringValue(node, key) == "" {
			return fmt.Errorf("missing required %s field", key)
		}
		return nil
	}
	switch typeName {
	case "shadowsocks":
		if stringValue(node, "plugin") != "" {
			return fmt.Errorf("Shadowsocks plugins are not supported")
		}
		if err := require("method"); err != nil {
			return err
		}
		if err := require("password"); err != nil {
			return err
		}
	case "vmess", "vless":
		if err := require("uuid"); err != nil {
			return err
		}
	case "trojan", "hysteria2", "anytls":
		if err := require("password"); err != nil {
			return err
		}
	case "tuic":
		if err := require("uuid"); err != nil {
			return err
		}
		if err := require("password"); err != nil {
			return err
		}
	}
	if typeName == "hysteria2" {
		if ports := stringsFromAny(node["server_ports"]); len(ports) > 0 {
			for _, item := range ports {
				bounds := strings.Split(item, ":")
				if len(bounds) > 2 {
					return fmt.Errorf("invalid server port range")
				}
				start, err := parsePort(bounds[0])
				if err != nil {
					return fmt.Errorf("invalid server port range")
				}
				if len(bounds) == 2 {
					end, err := parsePort(bounds[1])
					if err != nil || end < start {
						return fmt.Errorf("invalid server port range")
					}
				}
			}
		}
	}
	if typeName == "hysteria2" || typeName == "tuic" || typeName == "anytls" {
		tls := mapValue(node, "tls")
		if tls == nil || !boolValue(tls, "enabled") {
			return fmt.Errorf("TLS is required")
		}
	}
	if tls := mapValue(node, "tls"); tls != nil {
		if reality := mapValue(tls, "reality"); reality != nil && boolValue(reality, "enabled") {
			if stringValue(reality, "public_key") == "" {
				return fmt.Errorf("missing Reality public key")
			}
			utls := mapValue(tls, "utls")
			if utls == nil || !boolValue(utls, "enabled") || stringValue(utls, "fingerprint") == "" {
				return fmt.Errorf("Reality requires a uTLS fingerprint")
			}
		}
	}
	if obfs := mapValue(node, "obfs"); obfs != nil && stringValue(obfs, "type") != "" && stringValue(obfs, "password") == "" {
		return fmt.Errorf("missing obfuscation password")
	} else if obfs != nil && stringValue(obfs, "type") != "" && stringValue(obfs, "type") != "salamander" {
		return fmt.Errorf("unsupported obfuscation type")
	}
	return nil
}

func normalizeNodes(nodes []map[string]any) ([]map[string]any, []string) {
	result := make([]map[string]any, 0, len(nodes))
	warnings := make([]string, 0)
	used := make(map[string]bool)
	for index, node := range nodes {
		if len(result) >= maxNodes {
			warnings = append(warnings, fmt.Sprintf("node limit %d reached; remaining nodes ignored", maxNodes))
			break
		}
		typeName := strings.ToLower(stringValue(node, "type"))
		if !supportedOutboundTypes[typeName] {
			warnings = append(warnings, fmt.Sprintf("entry %d: unsupported outbound type", index+1))
			continue
		}
		node = sanitizeOutboundNode(node, typeName)
		if err := validateNodeBudget(node); err != nil {
			warnings = append(warnings, fmt.Sprintf("entry %d: node resource limit exceeded", index+1))
			continue
		}
		if typeName == "hysteria2" {
			if rawPorts := stringsFromAny(node["server_ports"]); len(rawPorts) > 0 {
				ports, err := normalizeHysteria2PortList(strings.Join(rawPorts, ","))
				if err != nil {
					warnings = append(warnings, fmt.Sprintf("entry %d: invalid server port range", index+1))
					continue
				}
				node["server_ports"] = ports
				delete(node, "server_port")
			}
		}
		server := stringValue(node, "server")
		port, validPort := strictPortValue(node, "server_port")
		hasPortRange := typeName == "hysteria2" && len(stringsFromAny(node["server_ports"])) > 0
		if server == "" || (!hasPortRange && !validPort) {
			warnings = append(warnings, fmt.Sprintf("entry %d: missing or invalid server/port", index+1))
			continue
		}
		if err := validateOutboundNode(node, typeName); err != nil {
			warnings = append(warnings, fmt.Sprintf("entry %d: %v", index+1, err))
			continue
		}
		baseTag := sanitizeTag(stringValue(node, "tag"), fmt.Sprintf("%s-%d", typeName, index+1))
		if reservedOutboundTags[baseTag] {
			baseTag = "node-" + baseTag
		}
		tag := baseTag
		for suffix := 2; used[tag]; suffix++ {
			tag = fmt.Sprintf("%s-%d", baseTag, suffix)
		}
		used[tag] = true
		node["type"] = typeName
		node["tag"] = tag
		node["server"] = strings.TrimSpace(server)
		if !hasPortRange {
			node["server_port"] = port
		}
		result = append(result, node)
	}
	return result, warnings
}

func sortedKeys(m map[string]any) []string {
	keys := make([]string, 0, len(m))
	for key := range m {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}

func urlUserSecret(u *url.URL) string {
	if u.User == nil {
		return ""
	}
	value, err := url.PathUnescape(u.User.String())
	if err != nil {
		return u.User.String()
	}
	return value
}
