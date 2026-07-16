package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"strings"
)

const helperVersion = "0.1.1"

type stringListFlag []string

func (s *stringListFlag) String() string { return strings.Join(*s, ",") }
func (s *stringListFlag) Set(value string) error {
	*s = append(*s, value)
	return nil
}

func main() {
	if len(os.Args) < 2 {
		usageAndExit()
	}
	var err error
	switch os.Args[1] {
	case "parse":
		err = runParse(os.Args[2:])
	case "build":
		err = runBuild(os.Args[2:])
	case "list":
		err = runList(os.Args[2:])
	case "servers":
		err = runServers(os.Args[2:])
	case "cidrs":
		err = runCIDRs(os.Args[2:])
	case "version", "--version", "-v":
		fmt.Printf("singbox-sub %s\n", helperVersion)
		return
	default:
		usageAndExit()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func usageAndExit() {
	fmt.Fprintln(os.Stderr, "usage: singbox-sub <parse|build|list|servers|cidrs|version> [options]")
	os.Exit(2)
}

func runParse(args []string) error {
	fs := flag.NewFlagSet("parse", flag.ContinueOnError)
	var inputs stringListFlag
	var output string
	fs.Var(&inputs, "input", "subscription input file (repeatable)")
	fs.Var(&inputs, "i", "subscription input file (repeatable)")
	fs.StringVar(&output, "output", "-", "node set output")
	fs.StringVar(&output, "o", "-", "node set output")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if len(inputs) == 0 {
		return fmt.Errorf("at least one --input is required")
	}
	set, err := parseInputs(inputs)
	if err != nil {
		return err
	}
	return writeJSON(output, set)
}

func runBuild(args []string) error {
	fs := flag.NewFlagSet("build", flag.ContinueOnError)
	options := buildOptions{}
	fs.StringVar(&options.NodesPath, "nodes", "", "node set path")
	fs.StringVar(&options.OutputPath, "output", "-", "config output path")
	fs.StringVar(&options.Mode, "mode", "china_direct", "china_direct, global or direct")
	fs.StringVar(&options.Selected, "selected", "auto", "selected outbound tag")
	fs.IntVar(&options.TCPPort, "tcp-port", 12345, "redirect listen port")
	fs.IntVar(&options.UDPPort, "udp-port", 12346, "tproxy listen port")
	fs.BoolVar(&options.UDPEnabled, "udp", true, "enable UDP tproxy inbound")
	fs.StringVar(&options.RulesDir, "rules-dir", "/koolshare/singbox/rules", "rule set directory")
	fs.StringVar(&options.RuntimeDir, "runtime-dir", "/tmp/singbox-runtime", "runtime directory")
	fs.StringVar(&options.LogPath, "log", "/tmp/upload/singbox_core.log", "core log path")
	fs.StringVar(&options.LogLevel, "log-level", "warn", "core log level")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if options.NodesPath == "" {
		return fmt.Errorf("--nodes is required")
	}
	config, err := buildConfig(options)
	if err != nil {
		return err
	}
	return writeJSON(options.OutputPath, config)
}

func runList(args []string) error {
	fs := flag.NewFlagSet("list", flag.ContinueOnError)
	var nodesPath, output string
	fs.StringVar(&nodesPath, "nodes", "", "node set path")
	fs.StringVar(&output, "output", "-", "output path")
	if err := fs.Parse(args); err != nil {
		return err
	}
	set, err := readNodeSet(nodesPath)
	if err != nil {
		return err
	}
	result := make([]map[string]any, 0, len(set.Nodes)+1)
	result = append(result, map[string]any{"tag": "auto", "type": "urltest"})
	for _, node := range set.Nodes {
		result = append(result, map[string]any{"tag": stringValue(node, "tag"), "type": stringValue(node, "type")})
	}
	return writeJSON(output, map[string]any{"nodes": result, "count": len(set.Nodes), "updated_at": set.UpdatedAt})
}

func runServers(args []string) error {
	fs := flag.NewFlagSet("servers", flag.ContinueOnError)
	var nodesPath string
	fs.StringVar(&nodesPath, "nodes", "", "node set path")
	if err := fs.Parse(args); err != nil {
		return err
	}
	set, err := readNodeSet(nodesPath)
	if err != nil {
		return err
	}
	encoder := json.NewEncoder(os.Stdout)
	for _, node := range set.Nodes {
		if err := encoder.Encode(map[string]any{"server": stringValue(node, "server"), "server_port": intValue(node, "server_port")}); err != nil {
			return err
		}
	}
	return nil
}
