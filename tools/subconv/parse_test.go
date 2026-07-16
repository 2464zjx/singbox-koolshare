package main

import (
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseCommonURIs(t *testing.T) {
	vmessJSON := `{"v":"2","ps":"vm-node","add":"vm.example.com","port":"443","id":"11111111-1111-1111-1111-111111111111","aid":"0","scy":"auto","net":"ws","host":"cdn.example.com","path":"/ws","tls":"tls","sni":"vm.example.com"}`
	vmess := "vmess://" + base64.RawStdEncoding.EncodeToString([]byte(vmessJSON))
	tests := []struct {
		name     string
		uri      string
		typeName string
		server   string
	}{
		{"ss", "ss://" + base64.RawURLEncoding.EncodeToString([]byte("aes-128-gcm:secret")) + "@ss.example.com:8388#SS%20Node", "shadowsocks", "ss.example.com"},
		{"vmess", vmess, "vmess", "vm.example.com"},
		{"vless", "vless://11111111-1111-1111-1111-111111111111@vl.example.com:443?security=reality&sni=www.example.com&fp=chrome&pbk=publickey&sid=abcd&type=grpc&serviceName=svc#VL", "vless", "vl.example.com"},
		{"trojan", "trojan://p%40ss%3Aword@tr.example.com:443?security=tls&sni=tr.example.com&type=ws&path=%2Ftr#TR", "trojan", "tr.example.com"},
		{"hysteria2", "hysteria2://user:pass@hy.example.com:8443?sni=hy.example.com&insecure=1&obfs=salamander&obfs-password=mask#HY2", "hysteria2", "hy.example.com"},
		{"tuic", "tuic://11111111-1111-1111-1111-111111111111:secret@tu.example.com:443?sni=tu.example.com&alpn=h3&congestion_control=bbr#TUIC", "tuic", "tu.example.com"},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			node, err := parseURI(test.uri)
			if err != nil {
				t.Fatal(err)
			}
			if got := stringValue(node, "type"); got != test.typeName {
				t.Fatalf("type=%q want %q", got, test.typeName)
			}
			if got := stringValue(node, "server"); got != test.server {
				t.Fatalf("server=%q want %q", got, test.server)
			}
			if intValue(node, "server_port") == 0 {
				t.Fatal("missing server port")
			}
		})
	}
}

func TestParseBase64URIListAndNormalizeTags(t *testing.T) {
	content := strings.Join([]string{
		"trojan://one@a.example.com:443#Same",
		"trojan://two@b.example.com:443#Same",
	}, "\n")
	encoded := base64.StdEncoding.EncodeToString([]byte(content))
	nodes, warnings, err := parseContent(maybeDecodeSubscription([]byte(encoded)))
	if err != nil {
		t.Fatal(err)
	}
	nodes, normalizedWarnings := normalizeNodes(nodes)
	warnings = append(warnings, normalizedWarnings...)
	if len(warnings) != 0 {
		t.Fatalf("unexpected warnings: %v", warnings)
	}
	if len(nodes) != 2 || stringValue(nodes[0], "tag") != "Same" || stringValue(nodes[1], "tag") != "Same-2" {
		t.Fatalf("unexpected normalized tags: %#v", nodes)
	}
}

func TestNormalizeTagsStayUniqueWhenSuffixAlreadyExists(t *testing.T) {
	base := func(tag string) map[string]any {
		return map[string]any{"type": "trojan", "tag": tag, "server": "example.com", "server_port": 443, "password": "secret"}
	}
	nodes, warnings := normalizeNodes([]map[string]any{base("Same"), base("Same"), base("Same-2"), base("proxy"), base("node-proxy")})
	if len(warnings) != 0 || len(nodes) != 5 {
		t.Fatalf("nodes=%#v warnings=%#v", nodes, warnings)
	}
	seen := make(map[string]bool)
	for _, node := range nodes {
		tag := stringValue(node, "tag")
		if seen[tag] {
			t.Fatalf("duplicate tag %q in %#v", tag, nodes)
		}
		seen[tag] = true
	}
}

func TestNormalizeNodesEnforcesRouterResourceLimit(t *testing.T) {
	input := make([]map[string]any, 0, maxNodes+17)
	for index := 0; index < maxNodes+17; index++ {
		input = append(input, map[string]any{
			"type":        "trojan",
			"tag":         "node",
			"server":      "example.com",
			"server_port": 443,
			"password":    "test-only-password",
			"tls":         map[string]any{"enabled": true},
		})
	}
	nodes, warnings := normalizeNodes(input)
	if len(nodes) != maxNodes {
		t.Fatalf("nodes=%d want resource ceiling %d", len(nodes), maxNodes)
	}
	if len(warnings) != 1 || !strings.Contains(warnings[0], "node limit 256 reached") {
		t.Fatalf("missing resource-limit warning: %#v", warnings)
	}
}

func TestParseClashYAML(t *testing.T) {
	yamlText := `
proxies:
  - name: clash-vless
    type: vless
    server: edge.example.com
    port: 443
    uuid: 11111111-1111-1111-1111-111111111111
    network: ws
    tls: true
    servername: edge.example.com
    client-fingerprint: chrome
    ws-opts:
      path: /ws
      headers:
        Host: cdn.example.com
  - name: clash-hy2
    type: hysteria2
    server: hy.example.com
    port: 8443
    password: secret
    sni: hy.example.com
    skip-cert-verify: false
`
	nodes, warnings, err := parseContent([]byte(yamlText))
	if err != nil {
		t.Fatal(err)
	}
	if len(warnings) != 0 || len(nodes) != 2 {
		t.Fatalf("nodes=%d warnings=%v", len(nodes), warnings)
	}
	if transport, ok := nodes[0]["transport"].(map[string]any); !ok || stringValue(transport, "type") != "ws" {
		t.Fatalf("missing ws transport: %#v", nodes[0])
	}
}

func TestClashHysteria2RatesAndHopInterval(t *testing.T) {
	node, err := clashProxyToOutbound(map[string]any{
		"name": "hy2", "type": "hysteria2", "server": "hy.example.com", "port": 443,
		"password": "secret", "up": "30 Mbps", "down": "200mbps", "hop-interval": 30,
	}, 1)
	if err != nil {
		t.Fatal(err)
	}
	if intValue(node, "up_mbps") != 30 || intValue(node, "down_mbps") != 200 || stringValue(node, "hop_interval") != "30s" {
		t.Fatalf("unexpected Hysteria2 conversion: %#v", node)
	}
}

func TestClashCertificatePinIsRejectedWithoutLeakingValue(t *testing.T) {
	const pin = "DO_NOT_LOG_CERTIFICATE_PIN"
	_, warnings, _ := parseClashProxyArray([]any{map[string]any{
		"name": "private-name", "type": "hysteria2", "server": "hy.example.com", "port": 443,
		"password": "secret", "fingerprint": pin,
	}})
	if len(warnings) != 1 || strings.Contains(warnings[0], pin) || strings.Contains(warnings[0], "private-name") {
		t.Fatalf("unsafe warning: %#v", warnings)
	}
}

func TestParseSingBoxJSONFiltersGroupOutbounds(t *testing.T) {
	raw := []byte(`{
  "outbounds": [
    {"type":"selector","tag":"select","outbounds":["a"]},
    {"type":"direct","tag":"direct"},
    {"type":"trojan","tag":"a","server":"a.example.com","server_port":443,"password":"secret","tls":{"enabled":true}}
  ]
}`)
	nodes, warnings, err := parseContent(raw)
	if err != nil {
		t.Fatal(err)
	}
	if len(warnings) != 0 || len(nodes) != 1 || stringValue(nodes[0], "type") != "trojan" {
		t.Fatalf("unexpected result: %#v %v", nodes, warnings)
	}
}

func TestBuildConfig(t *testing.T) {
	dir := t.TempDir()
	rulesDir := filepath.Join(dir, "rules")
	if err := os.MkdirAll(rulesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"geosite-cn.srs", "geoip-cn.srs"} {
		if err := os.WriteFile(filepath.Join(rulesDir, name), []byte("fixture"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	set := newNodeSet([]map[string]any{{
		"type": "trojan", "tag": "node-a", "server": "a.example.com", "server_port": 443, "password": "secret", "tls": map[string]any{"enabled": true},
	}}, nil)
	nodesPath := filepath.Join(dir, "nodes.json")
	if err := writeJSON(nodesPath, set); err != nil {
		t.Fatal(err)
	}
	config, err := buildConfig(buildOptions{
		NodesPath: nodesPath, Mode: "china_direct", Selected: "node-a", TCPPort: 12345, UDPPort: 12346, UDPEnabled: true,
		RulesDir: rulesDir, RuntimeDir: "/tmp/singbox", LogPath: "/tmp/upload/singbox_core.log", LogLevel: "info",
	})
	if err != nil {
		t.Fatal(err)
	}
	route := config["route"].(map[string]any)
	if route["final"] != "proxy" {
		t.Fatalf("unexpected route: %#v", route)
	}
	encoded, err := json.Marshal(config)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(encoded), `"type":"tproxy"`) || !strings.Contains(string(encoded), `"default":"node-a"`) {
		t.Fatalf("missing expected config fields: %s", encoded)
	}
}

func TestBuildConfigDefaultsToWarnLogging(t *testing.T) {
	dir := t.TempDir()
	set := newNodeSet([]map[string]any{{
		"type": "trojan", "tag": "node", "server": "example.com", "server_port": 443, "password": "secret",
	}}, nil)
	nodesPath := filepath.Join(dir, "nodes.json")
	if err := writeJSON(nodesPath, set); err != nil {
		t.Fatal(err)
	}
	config, err := buildConfig(buildOptions{
		NodesPath: nodesPath, Mode: "global", TCPPort: 12345, UDPPort: 12346,
		RuntimeDir: dir, LogPath: filepath.Join(dir, "core.log"),
	})
	if err != nil {
		t.Fatal(err)
	}
	if got := stringValue(config["log"].(map[string]any), "level"); got != "warn" {
		t.Fatalf("log level=%q want warn", got)
	}
}

func TestUnsupportedTransportIsSkipped(t *testing.T) {
	content := "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls&type=xhttp#bad"
	_, warnings, err := parseURILines(content)
	if err == nil || len(warnings) == 0 {
		t.Fatalf("expected unsupported transport error, got err=%v warnings=%v", err, warnings)
	}
}

func TestOfficialHysteria2PortHoppingAndDefaultPort(t *testing.T) {
	node, err := parseURI("hysteria2://secret@hy.example.com:123,5000-6000/?insecure=1#hop")
	if err != nil {
		t.Fatal(err)
	}
	ports := stringsFromAny(node["server_ports"])
	if len(ports) != 2 || ports[0] != "123:123" || ports[1] != "5000:6000" {
		t.Fatalf("unexpected port list: %#v", ports)
	}
	if _, exists := node["server_port"]; exists {
		t.Fatalf("server_port must be removed when server_ports is set: %#v", node)
	}

	defaultPort, err := parseURI("hy2://secret@hy.example.com/?insecure=1#default")
	if err != nil {
		t.Fatal(err)
	}
	if got := intValue(defaultPort, "server_port"); got != 443 {
		t.Fatalf("default port=%d want 443", got)
	}
}

func TestHysteria2MPortIsCanonicalized(t *testing.T) {
	node, err := parseURI("hysteria2://secret@hy.example.com:443/?mport=20000-20010,8443&insecure=1")
	if err != nil {
		t.Fatal(err)
	}
	ports := stringsFromAny(node["server_ports"])
	if len(ports) != 2 || ports[0] != "20000:20010" || ports[1] != "8443:8443" {
		t.Fatalf("unexpected canonical ports: %#v", ports)
	}
}

func TestHysteria2CertificatePinIsRejected(t *testing.T) {
	const pin = "DO_NOT_LOG_CERTIFICATE_PIN"
	_, err := parseURI("hysteria2://secret@hy.example.com:443/?pinSHA256=" + pin)
	if err == nil || strings.Contains(err.Error(), pin) {
		t.Fatalf("unexpected error: %v", err)
	}
}

func TestShadowsocksTrailingSlashAndLiteralPlusTag(t *testing.T) {
	credential := base64.RawURLEncoding.EncodeToString([]byte("aes-128-gcm:secret"))
	node, err := parseURI("ss://" + credential + "@ss.example.com:8388/#A+B")
	if err != nil {
		t.Fatal(err)
	}
	if got := stringValue(node, "tag"); got != "A+B" {
		t.Fatalf("tag=%q want literal plus", got)
	}
	if got := stringValue(node, "server"); got != "ss.example.com" {
		t.Fatalf("server=%q", got)
	}
}

func TestShadowsocksPluginIsRejected(t *testing.T) {
	credential := base64.RawURLEncoding.EncodeToString([]byte("aes-128-gcm:secret"))
	_, err := parseURI("ss://" + credential + "@ss.example.com:8388/?plugin=obfs-local%3Bobfs%3Dhttp")
	if err == nil || !strings.Contains(err.Error(), "plugins are not supported") {
		t.Fatalf("unexpected error: %v", err)
	}
}

func TestVMessGRPCPathFallbackAndInsecureTLS(t *testing.T) {
	vmessJSON := `{"v":"2","ps":"grpc","add":"vm.example.com","port":"443","id":"11111111-1111-1111-1111-111111111111","aid":"0","scy":"auto","net":"grpc","path":"grpc-service","tls":"tls","allowInsecure":"1"}`
	uri := "vmess://" + base64.RawStdEncoding.EncodeToString([]byte(vmessJSON))
	node, err := parseURI(uri)
	if err != nil {
		t.Fatal(err)
	}
	transport := mapValue(node, "transport")
	if got := stringValue(transport, "service_name"); got != "grpc-service" {
		t.Fatalf("service_name=%q", got)
	}
	tls := mapValue(node, "tls")
	if !boolValue(tls, "insecure") {
		t.Fatalf("allowInsecure was not preserved: %#v", tls)
	}
}

func TestRealityWithoutPublicKeyIsRejected(t *testing.T) {
	_, err := parseURI("vless://11111111-1111-1111-1111-111111111111@example.com:443?security=reality&sni=example.com")
	if err == nil || !strings.Contains(err.Error(), "missing Reality public key") {
		t.Fatalf("unexpected error: %v", err)
	}
}

func TestRealityWithoutUTLSFingerprintIsRejected(t *testing.T) {
	_, err := parseURI("vless://11111111-1111-1111-1111-111111111111@example.com:443?security=reality&sni=example.com&pbk=Fudv3kAOqtw6LuctHGr9pEYlg8oqeo-pBOOVb6f8ti0")
	if err == nil || !strings.Contains(err.Error(), "uTLS fingerprint") {
		t.Fatalf("unexpected error: %v", err)
	}
}

func TestMalformedURIErrorDoesNotExposeCredential(t *testing.T) {
	const secret = "DO_NOT_LOG_THIS_PASSWORD"
	_, err := parseURI("trojan://" + secret + "@example.com:443?type=secret-transport")
	if err == nil {
		t.Fatal("expected an error")
	}
	if strings.Contains(err.Error(), secret) || strings.Contains(err.Error(), "secret-transport") {
		t.Fatalf("error exposed subscription data: %q", err)
	}
}

func TestNormalizeRejectsIPv6ServerAndMissingSecrets(t *testing.T) {
	nodes, warnings := normalizeNodes([]map[string]any{
		{"type": "trojan", "tag": "v6", "server": "2001:db8::1", "server_port": 443, "password": "secret"},
		{"type": "trojan", "tag": "empty", "server": "example.com", "server_port": 443, "password": ""},
		{"type": "trojan", "tag": "fraction", "server": "example.com", "server_port": 443.5, "password": "secret"},
	})
	if len(nodes) != 0 || len(warnings) != 3 {
		t.Fatalf("nodes=%#v warnings=%#v", nodes, warnings)
	}
}

func TestNormalizeReservesInternalTagsAndDropsDialerInjection(t *testing.T) {
	nodes, warnings := normalizeNodes([]map[string]any{{
		"type": "vless", "tag": "proxy", "server": "example.com", "server_port": 443,
		"uuid": "11111111-1111-1111-1111-111111111111", "routing_mark": 1234,
		"bind_interface": "br0", "netns": "/proc/1/ns/net", "detour": "foreign",
		"tls": map[string]any{
			"enabled": true, "server_name": "example.com", "certificate_path": "/etc/shadow",
		},
	}})
	if len(warnings) != 0 || len(nodes) != 1 {
		t.Fatalf("nodes=%#v warnings=%#v", nodes, warnings)
	}
	node := nodes[0]
	if got := stringValue(node, "tag"); got != "node-proxy" {
		t.Fatalf("reserved tag was not rewritten: %q", got)
	}
	for _, key := range []string{"routing_mark", "bind_interface", "netns", "detour"} {
		if _, exists := node[key]; exists {
			t.Fatalf("unsafe key %q survived: %#v", key, node)
		}
	}
	tls := mapValue(node, "tls")
	if _, exists := tls["certificate_path"]; exists {
		t.Fatalf("unsafe TLS path survived: %#v", tls)
	}
}

func TestParseInputsRejectsTooManyFilesBeforeReading(t *testing.T) {
	paths := make([]string, maxInputFiles+1)
	_, err := parseInputs(paths)
	if err == nil || !strings.Contains(err.Error(), "too many input files") {
		t.Fatalf("unexpected error: %v", err)
	}
}

func TestJSONWithTrailingContentIsRejected(t *testing.T) {
	_, _, ok := parseJSONContent([]byte(`{"servers":[]} trailing-secret`))
	if ok {
		t.Fatal("JSON with trailing content must not be accepted")
	}
}
