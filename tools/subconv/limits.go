package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"

	"gopkg.in/yaml.v3"
)

// validateJSONBudget tokenizes before Decode(&any), preventing deeply nested
// or extremely fragmented input from reaching the allocation-heavy generic
// representation. The raw input itself is already capped by readLimited.
func validateJSONBudget(raw []byte) error {
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	depth := 0
	tokens := 0
	scalarBytes := 0
	for {
		token, err := decoder.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			return fmt.Errorf("invalid JSON")
		}
		tokens++
		if tokens > maxJSONTokens {
			return fmt.Errorf("JSON token limit exceeded")
		}
		switch value := token.(type) {
		case json.Delim:
			switch value {
			case '{', '[':
				depth++
				if depth > maxJSONDepth {
					return fmt.Errorf("JSON nesting limit exceeded")
				}
			case '}', ']':
				depth--
				if depth < 0 {
					return fmt.Errorf("invalid JSON structure")
				}
			}
		case string:
			if len(value) > maxScalarSize {
				return fmt.Errorf("JSON scalar limit exceeded")
			}
			scalarBytes += len(value)
		case json.Number:
			scalarBytes += len(value.String())
		}
		if scalarBytes > maxInputSize {
			return fmt.Errorf("JSON scalar budget exceeded")
		}
	}
	if depth != 0 || tokens == 0 {
		return fmt.Errorf("invalid JSON structure")
	}
	return nil
}

func validateYAMLNode(node *yaml.Node, depth int, count *int) error {
	if node == nil {
		return fmt.Errorf("invalid YAML node")
	}
	(*count)++
	if *count > maxYAMLNodes {
		return fmt.Errorf("YAML node limit exceeded")
	}
	if depth > maxYAMLDepth {
		return fmt.Errorf("YAML nesting limit exceeded")
	}
	if node.Kind == yaml.AliasNode {
		return fmt.Errorf("YAML aliases are not accepted")
	}
	if node.Kind == yaml.ScalarNode && len(node.Value) > maxScalarSize {
		return fmt.Errorf("YAML scalar limit exceeded")
	}
	for _, child := range node.Content {
		if err := validateYAMLNode(child, depth+1, count); err != nil {
			return err
		}
	}
	return nil
}

func yamlProxiesNode(document *yaml.Node) (*yaml.Node, error) {
	if document.Kind != yaml.DocumentNode || len(document.Content) != 1 {
		return nil, fmt.Errorf("YAML document root is invalid")
	}
	root := document.Content[0]
	if root.Kind != yaml.MappingNode || len(root.Content)%2 != 0 {
		return nil, fmt.Errorf("YAML root is not a mapping")
	}
	for index := 0; index < len(root.Content); index += 2 {
		key := root.Content[index]
		value := root.Content[index+1]
		if key.Kind == yaml.ScalarNode && key.Value == "proxies" {
			if value.Kind != yaml.SequenceNode {
				return nil, fmt.Errorf("YAML proxies is not a sequence")
			}
			return value, nil
		}
	}
	return nil, fmt.Errorf("YAML proxies is missing")
}

func validateNodeBudget(value any) error {
	values := 0
	scalarBytes := 0
	var walk func(any, int) error
	walk = func(current any, depth int) error {
		if depth > maxNodeDepth {
			return fmt.Errorf("node nesting limit exceeded")
		}
		values++
		if values > maxNodeValues {
			return fmt.Errorf("node value limit exceeded")
		}
		addScalar := func(size int) error {
			if size > maxScalarSize {
				return fmt.Errorf("node scalar limit exceeded")
			}
			scalarBytes += size
			if scalarBytes > maxNodeScalarBytes {
				return fmt.Errorf("node scalar budget exceeded")
			}
			return nil
		}
		switch typed := current.(type) {
		case nil, bool, int, int32, int64, uint, uint32, uint64, float32, float64:
			return nil
		case json.Number:
			return addScalar(len(typed.String()))
		case string:
			return addScalar(len(typed))
		case []string:
			for _, item := range typed {
				if err := walk(item, depth+1); err != nil {
					return err
				}
			}
			return nil
		case []any:
			for _, item := range typed {
				if err := walk(item, depth+1); err != nil {
					return err
				}
			}
			return nil
		case map[string]any:
			for key, item := range typed {
				if err := addScalar(len(key)); err != nil {
					return err
				}
				if err := walk(item, depth+1); err != nil {
					return err
				}
			}
			return nil
		default:
			return fmt.Errorf("node contains unsupported value type")
		}
	}
	return walk(value, 0)
}

func validateNodeSetOutput(set NodeSet) error {
	encoded, err := json.MarshalIndent(set, "", "  ")
	if err != nil {
		return err
	}
	if len(encoded)+1 > maxInputSize {
		return fmt.Errorf("normalized node set exceeds %d bytes", maxInputSize)
	}
	return nil
}
