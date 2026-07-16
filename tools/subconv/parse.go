package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"strings"

	"gopkg.in/yaml.v3"
)

func parseInputs(paths []string) (NodeSet, error) {
	if len(paths) > maxInputFiles {
		return NodeSet{}, fmt.Errorf("too many input files (maximum %d)", maxInputFiles)
	}
	allNodes := make([]map[string]any, 0)
	warnings := make([]string, 0)
	totalBytes := 0
	for _, path := range paths {
		if len(allNodes) >= maxNodes {
			warnings = append(warnings, fmt.Sprintf("node limit %d reached; later inputs ignored", maxNodes))
			break
		}
		raw, err := readLimited(path)
		if err != nil {
			return NodeSet{}, fmt.Errorf("read %s: %w", path, err)
		}
		totalBytes += len(raw)
		if totalBytes > maxInputSize {
			return NodeSet{}, fmt.Errorf("combined input exceeds %d bytes", maxInputSize)
		}
		nodes, sourceWarnings, err := parseContent(maybeDecodeSubscription(raw))
		if err != nil {
			return NodeSet{}, fmt.Errorf("parse %s: %w", path, err)
		}
		for _, warning := range sourceWarnings {
			warnings = append(warnings, fmt.Sprintf("%s: %s", path, warning))
		}
		remaining := maxNodes - len(allNodes)
		if len(nodes) > remaining {
			allNodes = append(allNodes, nodes[:remaining]...)
			warnings = append(warnings, fmt.Sprintf("node limit %d reached; remaining nodes ignored", maxNodes))
			break
		}
		allNodes = append(allNodes, nodes...)
	}
	allNodes, normalizedWarnings := normalizeNodes(allNodes)
	warnings = append(warnings, normalizedWarnings...)
	if len(allNodes) == 0 {
		return NodeSet{}, fmt.Errorf("no supported nodes found")
	}
	set := newNodeSet(allNodes, warnings)
	if err := validateNodeSetOutput(set); err != nil {
		return NodeSet{}, err
	}
	return set, nil
}

func parseContent(raw []byte) ([]map[string]any, []string, error) {
	raw = bytes.TrimSpace(bytes.TrimPrefix(raw, []byte{0xef, 0xbb, 0xbf}))
	if len(raw) == 0 {
		return nil, nil, fmt.Errorf("empty subscription")
	}
	if raw[0] == '{' || raw[0] == '[' {
		if nodes, warnings, ok := parseJSONContent(raw); ok {
			return nodes, warnings, nil
		}
		return nil, nil, fmt.Errorf("invalid or over-complex JSON subscription")
	}
	if bytes.Contains(raw, []byte("proxies:")) || bytes.Contains(raw, []byte("proxies :")) {
		if nodes, warnings, ok := parseYAMLContent(raw); ok {
			return nodes, warnings, nil
		}
		return nil, nil, fmt.Errorf("invalid or over-complex YAML subscription")
	}
	return parseURILines(string(raw))
}

func parseJSONContent(raw []byte) ([]map[string]any, []string, bool) {
	if validateJSONBudget(raw) != nil {
		return nil, nil, false
	}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	var value any
	if err := decoder.Decode(&value); err != nil {
		return nil, nil, false
	}
	var trailing any
	if err := decoder.Decode(&trailing); err != io.EOF {
		return nil, nil, false
	}
	switch root := value.(type) {
	case map[string]any:
		if rawOutbounds, ok := root["outbounds"].([]any); ok {
			capacity := len(rawOutbounds)
			if capacity > maxNodes {
				capacity = maxNodes
			}
			nodes := make([]map[string]any, 0, capacity)
			warnings := make([]string, 0)
			for index, item := range rawOutbounds {
				if index >= maxNodes {
					warnings = append(warnings, fmt.Sprintf("node limit %d reached; remaining outbounds ignored", maxNodes))
					break
				}
				outbound, ok := item.(map[string]any)
				if !ok {
					warnings = append(warnings, fmt.Sprintf("outbound %d is not an object", index+1))
					continue
				}
				if supportedOutboundTypes[strings.ToLower(stringValue(outbound, "type"))] {
					nodes = append(nodes, outbound)
				}
			}
			return nodes, warnings, true
		}
		if rawProxies, ok := root["proxies"].([]any); ok {
			return parseClashProxyArray(rawProxies)
		}
		if rawServers, ok := root["servers"].([]any); ok {
			return parseSIP008(rawServers), nil, true
		}
		if stringValue(root, "server") != "" && stringValue(root, "method") != "" {
			return parseSIP008([]any{root}), nil, true
		}
	case []any:
		return parseSIP008(root), nil, true
	}
	return nil, nil, false
}

func parseYAMLContent(raw []byte) ([]map[string]any, []string, bool) {
	decoder := yaml.NewDecoder(bytes.NewReader(raw))
	var document yaml.Node
	if err := decoder.Decode(&document); err != nil {
		return nil, nil, false
	}
	var trailing yaml.Node
	if err := decoder.Decode(&trailing); err != io.EOF {
		return nil, nil, false
	}
	count := 0
	if validateYAMLNode(&document, 0, &count) != nil {
		return nil, nil, false
	}
	sequence, err := yamlProxiesNode(&document)
	if err != nil {
		return nil, nil, false
	}
	items := make([]any, 0, min(len(sequence.Content), maxNodes))
	warnings := make([]string, 0)
	for index, child := range sequence.Content {
		if index >= maxNodes {
			warnings = append(warnings, fmt.Sprintf("node limit %d reached; remaining proxies ignored", maxNodes))
			break
		}
		var proxy map[string]any
		if err := child.Decode(&proxy); err != nil {
			warnings = append(warnings, fmt.Sprintf("proxy %d is invalid", index+1))
			continue
		}
		items = append(items, proxy)
	}
	nodes, parsedWarnings, ok := parseClashProxyArray(items)
	return nodes, append(warnings, parsedWarnings...), ok
}

func parseURILines(content string) ([]map[string]any, []string, error) {
	scanner := bufio.NewScanner(strings.NewReader(content))
	buffer := make([]byte, 64*1024)
	scanner.Buffer(buffer, maxURILineSize+4096)
	nodes := make([]map[string]any, 0)
	warnings := make([]string, 0)
	lineNumber := 0
	processed := 0
	for scanner.Scan() {
		lineNumber++
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "//") {
			continue
		}
		if processed >= maxNodes {
			warnings = append(warnings, fmt.Sprintf("node limit %d reached; remaining lines ignored", maxNodes))
			break
		}
		processed++
		if len(line) > maxURILineSize {
			warnings = append(warnings, fmt.Sprintf("line %d ignored: URI exceeds size limit", lineNumber))
			continue
		}
		node, err := parseURI(line)
		if err != nil {
			warnings = append(warnings, fmt.Sprintf("line %d ignored: %v", lineNumber, err))
			continue
		}
		nodes = append(nodes, node)
	}
	if err := scanner.Err(); err != nil {
		return nil, warnings, fmt.Errorf("subscription URI line exceeds size limit")
	}
	if len(nodes) == 0 {
		return nil, warnings, fmt.Errorf("no valid proxy URI found")
	}
	return nodes, warnings, nil
}

func parseSIP008(items []any) []map[string]any {
	capacity := len(items)
	if capacity > maxNodes {
		capacity = maxNodes
	}
	nodes := make([]map[string]any, 0, capacity)
	for index, item := range items {
		if index >= maxNodes {
			break
		}
		server, ok := item.(map[string]any)
		if !ok {
			continue
		}
		port, _ := strictPortValue(server, "server_port", "server-port", "port")
		node := map[string]any{
			"type":        "shadowsocks",
			"tag":         sanitizeTag(stringValue(server, "remarks", "name", "tag"), fmt.Sprintf("ss-%d", index+1)),
			"server":      stringValue(server, "server"),
			"server_port": port,
			"method":      stringValue(server, "method", "cipher"),
			"password":    stringValue(server, "password"),
		}
		if plugin := stringValue(server, "plugin"); plugin != "" {
			node["plugin"] = plugin
			if opts := stringValue(server, "plugin_opts", "plugin-opts"); opts != "" {
				node["plugin_opts"] = opts
			}
		}
		nodes = append(nodes, node)
	}
	return nodes
}
