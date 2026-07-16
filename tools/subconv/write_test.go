package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestConcurrentListWritesRemainCompleteJSON(t *testing.T) {
	dir := t.TempDir()
	nodesPath := filepath.Join(dir, "nodes.json")
	outputPath := filepath.Join(dir, "singbox_nodes.json")
	set := newNodeSet([]map[string]any{
		{
			"type":        "shadowsocks",
			"tag":         "concurrent-node",
			"server":      "198.51.100.8",
			"server_port": 8388,
			"method":      "aes-128-gcm",
			"password":    "test-only-password",
		},
	}, nil)
	if err := writeJSON(nodesPath, set); err != nil {
		t.Fatal(err)
	}
	if err := runList([]string{"--nodes", nodesPath, "--output", outputPath}); err != nil {
		t.Fatal(err)
	}

	validate := func() error {
		var raw []byte
		var err error
		for attempt := 0; attempt < 100; attempt++ {
			raw, err = os.ReadFile(outputPath)
			if err == nil {
				break
			}
			// Windows can briefly deny opens while another goroutine atomically
			// replaces the file. The router target is Unix, where rename and reads
			// do not have this sharing restriction.
			time.Sleep(time.Millisecond)
		}
		if err != nil {
			return err
		}
		var result struct {
			Nodes []map[string]any `json:"nodes"`
			Count int              `json:"count"`
		}
		if err := json.Unmarshal(raw, &result); err != nil {
			return err
		}
		if result.Count != 1 || len(result.Nodes) != 2 {
			return errors.New("node list is incomplete")
		}
		return nil
	}

	const writers = 12
	const writesPerWriter = 20
	errorsFound := make(chan error, writers*writesPerWriter+1)
	stopReader := make(chan struct{})
	readerDone := make(chan struct{})
	go func() {
		defer close(readerDone)
		for {
			select {
			case <-stopReader:
				return
			default:
				if err := validate(); err != nil {
					errorsFound <- err
					return
				}
			}
		}
	}()

	var wait sync.WaitGroup
	wait.Add(writers)
	for writer := 0; writer < writers; writer++ {
		go func() {
			defer wait.Done()
			for attempt := 0; attempt < writesPerWriter; attempt++ {
				if err := runList([]string{"--nodes", nodesPath, "--output", outputPath}); err != nil {
					errorsFound <- err
					return
				}
			}
		}()
	}
	wait.Wait()
	close(stopReader)
	<-readerDone
	close(errorsFound)
	for err := range errorsFound {
		if err != nil {
			t.Fatal(err)
		}
	}
	if err := validate(); err != nil {
		t.Fatal(err)
	}

	leftovers, err := filepath.Glob(filepath.Join(dir, ".singbox_nodes.json.tmp-*"))
	if err != nil {
		t.Fatal(err)
	}
	if len(leftovers) != 0 {
		t.Fatalf("temporary files were not cleaned: %v", leftovers)
	}
}
