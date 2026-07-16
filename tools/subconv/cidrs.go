package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"net"
	"os"
	"sort"
	"strings"
)

func runCIDRs(args []string) error {
	fs := flag.NewFlagSet("cidrs", flag.ContinueOnError)
	var input, output string
	fs.StringVar(&input, "input", "", "decompiled rule-set JSON")
	fs.StringVar(&output, "output", "-", "IPv4 CIDR output")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if input == "" {
		return fmt.Errorf("--input is required")
	}
	raw, err := readLimited(input)
	if err != nil {
		return err
	}
	var source struct {
		Rules []struct {
			IPCIDR []string `json:"ip_cidr"`
		} `json:"rules"`
	}
	if err := json.Unmarshal(raw, &source); err != nil {
		return err
	}
	unique := make(map[string]bool)
	for _, rule := range source.Rules {
		for _, value := range rule.IPCIDR {
			ip, network, err := net.ParseCIDR(strings.TrimSpace(value))
			if err != nil || ip.To4() == nil {
				continue
			}
			unique[network.String()] = true
		}
	}
	if len(unique) == 0 {
		return fmt.Errorf("no IPv4 CIDRs found")
	}
	values := make([]string, 0, len(unique))
	for value := range unique {
		values = append(values, value)
	}
	sort.Strings(values)
	content := []byte(strings.Join(values, "\n") + "\n")
	if output == "-" {
		_, err = os.Stdout.Write(content)
		return err
	}
	tmp := output + ".tmp"
	if err := os.WriteFile(tmp, content, 0o644); err != nil {
		return err
	}
	if err := os.Rename(tmp, output); err != nil {
		_ = os.Remove(output)
		if retryErr := os.Rename(tmp, output); retryErr != nil {
			_ = os.Remove(tmp)
			return retryErr
		}
	}
	return nil
}
