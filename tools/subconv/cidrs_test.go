package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCIDRs(t *testing.T) {
	dir := t.TempDir()
	input := filepath.Join(dir, "rules.json")
	output := filepath.Join(dir, "cidrs.txt")
	if err := os.WriteFile(input, []byte(`{"version":1,"rules":[{"ip_cidr":["1.2.3.0/24","2001:db8::/32","bad"]}]}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := runCIDRs([]string{"--input", input, "--output", output}); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(output)
	if err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(string(raw)) != "1.2.3.0/24" {
		t.Fatalf("unexpected output: %q", raw)
	}
}
