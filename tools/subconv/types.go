package main

import "time"

const (
	nodeSetVersion = 1
	// The helper runs on a router and parses subscription data received from a
	// remote server. Two MiB is ample for the 256 nodes the plugin can use while
	// keeping the parser's unavoidable input copies bounded.
	maxInputSize  = 2 << 20
	maxInputFiles = 8

	// Structured inputs are checked before they are materialized as generic Go
	// maps. These limits are deliberately much higher than ordinary proxy
	// records, but low enough to reject parser-amplification payloads.
	maxURILineSize    = 64 << 10
	maxDecodedURISize = 64 << 10
	maxScalarSize     = 64 << 10
	maxJSONDepth      = 64
	maxJSONTokens     = 65536
	maxYAMLDepth      = 64
	maxYAMLNodes      = 32768

	// Only a shallow, JSON-compatible subset is useful in a sing-box outbound.
	// Limit both shape and aggregate text so allow-listed fields such as headers
	// or certificate cannot carry an otherwise unbounded object graph.
	maxNodeDepth       = 8
	maxNodeValues      = 2048
	maxNodeScalarBytes = 64 << 10
	// Every imported node is included in the automatic urltest group. Keep the
	// ceiling conservative for a router: a hostile or unusually large
	// subscription must not schedule thousands of periodic probes.
	maxNodes = 256
)

type NodeSet struct {
	Version   int              `json:"version"`
	UpdatedAt string           `json:"updated_at"`
	Nodes     []map[string]any `json:"nodes"`
	Warnings  []string         `json:"warnings,omitempty"`
}

func newNodeSet(nodes []map[string]any, warnings []string) NodeSet {
	return NodeSet{
		Version:   nodeSetVersion,
		UpdatedAt: time.Now().UTC().Format(time.RFC3339),
		Nodes:     nodes,
		Warnings:  warnings,
	}
}

var supportedOutboundTypes = map[string]bool{
	"shadowsocks": true,
	"vmess":       true,
	"vless":       true,
	"trojan":      true,
	"hysteria2":   true,
	"tuic":        true,
	"socks":       true,
	"http":        true,
	"anytls":      true,
}
