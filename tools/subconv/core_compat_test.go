package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// This optional integration test lets release builds validate the generated
// JSON with the exact bundled sing-box binary. Normal `go test` stays hermetic.
func TestGeneratedConfigWithBundledCore(t *testing.T) {
	core := os.Getenv("SING_BOX_TEST_BINARY")
	rulesDir := os.Getenv("SING_BOX_TEST_RULES_DIR")
	if core == "" || rulesDir == "" {
		t.Skip("set SING_BOX_TEST_BINARY and SING_BOX_TEST_RULES_DIR for core compatibility validation")
	}
	dir := t.TempDir()
	tls := map[string]any{"enabled": true, "server_name": "example.com", "insecure": true}
	realityTLS := map[string]any{"enabled": true, "server_name": "example.com", "utls": map[string]any{"enabled": true, "fingerprint": "chrome"}, "reality": map[string]any{
		"enabled": true, "public_key": "Fudv3kAOqtw6LuctHGr9pEYlg8oqeo-pBOOVb6f8ti0", "short_id": "0123456789abcdef",
	}}
	set := newNodeSet([]map[string]any{
		{"type": "shadowsocks", "tag": "compat-ss", "server": "198.51.100.1", "server_port": 8388, "method": "aes-128-gcm", "password": "test-only-password"},
		{"type": "vmess", "tag": "compat-vmess", "server": "example.com", "server_port": 443, "uuid": "11111111-1111-1111-1111-111111111111", "security": "auto", "tls": tls, "transport": map[string]any{"type": "ws", "path": "/ws", "headers": map[string]any{"Host": "cdn.example.com"}}},
		{"type": "vless", "tag": "compat-vless", "server": "example.com", "server_port": 443, "uuid": "22222222-2222-2222-2222-222222222222", "tls": realityTLS, "transport": map[string]any{"type": "grpc", "service_name": "compat"}},
		{"type": "trojan", "tag": "compat-trojan", "server": "example.com", "server_port": 443, "password": "test-only-password", "tls": tls},
		{"type": "hysteria2", "tag": "compat-hysteria2", "server": "example.com", "server_port": 443, "server_ports": []string{"443", "5000:5002"}, "password": "test-only-password", "obfs": map[string]any{"type": "salamander", "password": "test-only-obfs-password"}, "tls": tls},
		{"type": "tuic", "tag": "compat-tuic", "server": "example.com", "server_port": 443, "uuid": "33333333-3333-3333-3333-333333333333", "password": "test-only-password", "congestion_control": "cubic", "udp_relay_mode": "native", "tls": tls},
	}, nil)
	nodesPath := filepath.Join(dir, "nodes.json")
	if err := writeJSON(nodesPath, set); err != nil {
		t.Fatal(err)
	}
	config, err := buildConfig(buildOptions{
		NodesPath: nodesPath, Mode: "china_direct", Selected: "compat-trojan",
		TCPPort: 12345, UDPPort: 12346, UDPEnabled: true, RulesDir: rulesDir,
		RuntimeDir: filepath.Join(dir, "runtime"), LogPath: filepath.Join(dir, "core.log"), LogLevel: "info",
	})
	if err != nil {
		t.Fatal(err)
	}
	configPath := filepath.Join(dir, "config.json")
	if err := writeJSON(configPath, config); err != nil {
		t.Fatal(err)
	}
	command := exec.Command(core, "check", "-c", configPath)
	if output, err := command.CombinedOutput(); err != nil {
		t.Fatalf("sing-box check failed: %v\n%s", err, output)
	}
}
