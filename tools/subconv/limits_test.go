package main

import (
	"encoding/base64"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"gopkg.in/yaml.v3"
)

func TestReadLimitedBoundary(t *testing.T) {
	dir := t.TempDir()
	exact := filepath.Join(dir, "exact")
	over := filepath.Join(dir, "over")
	if err := os.WriteFile(exact, make([]byte, maxInputSize), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(over, make([]byte, maxInputSize+1), 0o600); err != nil {
		t.Fatal(err)
	}
	if data, err := readLimited(exact); err != nil || len(data) != maxInputSize {
		t.Fatalf("exact boundary: len=%d err=%v", len(data), err)
	}
	if _, err := readLimited(over); err == nil {
		t.Fatal("input above the boundary was accepted")
	}
}

func TestStructuredInputBudgets(t *testing.T) {
	jsonAtDepth := []byte(strings.Repeat("[", maxJSONDepth) + "0" + strings.Repeat("]", maxJSONDepth))
	jsonOverDepth := []byte(strings.Repeat("[", maxJSONDepth+1) + "0" + strings.Repeat("]", maxJSONDepth+1))
	if err := validateJSONBudget(jsonAtDepth); err != nil {
		t.Fatalf("JSON at depth limit rejected: %v", err)
	}
	if err := validateJSONBudget(jsonOverDepth); err == nil {
		t.Fatal("over-deep JSON was accepted")
	}
	if err := validateJSONBudget([]byte(`{"x":"`)); err == nil {
		t.Fatal("malformed JSON was accepted")
	}
	if err := validateJSONBudget([]byte("{\"x\":\"" + strings.Repeat("x", maxScalarSize+1) + "\"}")); err == nil {
		t.Fatal("oversized JSON scalar was accepted")
	}
	if err := validateJSONBudget([]byte("[" + strings.Repeat("0,", maxJSONTokens) + "0]")); err == nil {
		t.Fatal("over-tokenized JSON was accepted")
	}

	var document yaml.Node
	if err := yaml.Unmarshal([]byte("proxies:\n  - &proxy {name: a, type: trojan, server: a.example.com, port: 443, password: p}\n  - *proxy\n"), &document); err != nil {
		t.Fatal(err)
	}
	count := 0
	if err := validateYAMLNode(&document, 0, &count); err == nil {
		t.Fatal("YAML alias was accepted")
	}
	var scalarDocument yaml.Node
	if err := yaml.Unmarshal([]byte("proxies:\n  - name: "+strings.Repeat("x", maxScalarSize+1)+"\n"), &scalarDocument); err != nil {
		t.Fatal(err)
	}
	count = 0
	if err := validateYAMLNode(&scalarDocument, 0, &count); err == nil {
		t.Fatal("oversized YAML scalar was accepted")
	}
}

func TestURILimitsAndSecretSafeErrors(t *testing.T) {
	secret := "DO_NOT_EXPOSE_THIS_SUBSCRIPTION_SECRET"
	oversized := "trojan://" + strings.Repeat("x", maxURILineSize) + "@example.com:443"
	if _, warnings, err := parseURILines(oversized); err == nil || len(warnings) == 0 {
		t.Fatalf("oversized URI was not rejected: err=%v warnings=%v", err, warnings)
	}
	vmessJSON := "{\"add\":\"example.com\",\"port\":443,\"id\":\"" + secret + "\"}{}"
	vmess := "vmess://" + base64.RawStdEncoding.EncodeToString([]byte(vmessJSON))
	_, err := parseURI(vmess)
	if err == nil {
		t.Fatal("VMess JSON with trailing content was accepted")
	}
	if strings.Contains(err.Error(), secret) {
		t.Fatalf("error leaked secret: %v", err)
	}
	tooLargeDecoded := base64.RawStdEncoding.EncodeToString(make([]byte, maxDecodedURISize+1))
	if _, err := parseURI("vmess://" + tooLargeDecoded); err == nil {
		t.Fatal("oversized decoded VMess payload was accepted")
	}
}

func TestNodeAndOutputBudgets(t *testing.T) {
	oversized := map[string]any{
		"type": "http", "tag": "large", "server": "example.com", "server_port": 443,
		"headers": map[string]any{"X-Test": strings.Repeat("x", maxNodeScalarBytes+1)},
	}
	nodes, warnings := normalizeNodes([]map[string]any{oversized})
	if len(nodes) != 0 || len(warnings) != 1 || strings.Contains(warnings[0], strings.Repeat("x", 32)) {
		t.Fatalf("node budget did not fail safely: nodes=%d warnings=%v", len(nodes), warnings)
	}

	set := newNodeSet(make([]map[string]any, maxNodes), nil)
	for index := range set.Nodes {
		set.Nodes[index] = map[string]any{"type": "trojan", "tag": "n", "server": "example.com", "server_port": 443, "password": strings.Repeat("p", 9000)}
	}
	if err := validateNodeSetOutput(set); err == nil {
		t.Fatal("oversized normalized output was accepted")
	}
}

func TestInputAfterNodeLimitIsNotRead(t *testing.T) {
	dir := t.TempDir()
	first := filepath.Join(dir, "nodes.txt")
	lines := make([]string, maxNodes)
	for index := range lines {
		lines[index] = "trojan://password@example.com:443#node"
	}
	if err := os.WriteFile(first, []byte(strings.Join(lines, "\n")), 0o600); err != nil {
		t.Fatal(err)
	}
	missing := filepath.Join(dir, "must-not-be-read")
	set, err := parseInputs([]string{first, missing})
	if err != nil {
		t.Fatalf("later input was read after node limit: %v", err)
	}
	if len(set.Nodes) != maxNodes {
		t.Fatalf("nodes=%d want %d", len(set.Nodes), maxNodes)
	}
}
