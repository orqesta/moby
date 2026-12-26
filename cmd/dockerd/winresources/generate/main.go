// Command generate prepares the Windows resource description for dockerd.
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type metadata struct {
	version, commit, product, packager, filename, buildTime string
}

type resourceVersion struct {
	Fixed struct {
		FileVersion    string `json:"file_version"`
		ProductVersion string `json:"product_version"`
		Type           string `json:"type"`
	} `json:"fixed"`
	Info map[string]map[string]string `json:"info"`
}

// versionQuad keeps the leading numeric version used by Windows resources.
// Development versions without a numeric prefix have a zero file version.
func versionQuad(version string) (string, error) {
	end := 0
	for end < len(version) && (version[end] >= '0' && version[end] <= '9' || version[end] == '.') {
		end++
	}
	prefix := strings.TrimSuffix(version[:end], ".")
	parts := strings.Split(prefix, ".")
	quad := [4]string{"0", "0", "0", "0"}
	if len(parts) > len(quad) {
		return "", fmt.Errorf("invalid Windows version %q", version)
	}
	for i, part := range parts {
		if part == "" {
			if prefix == "" {
				break
			}
			return "", fmt.Errorf("invalid Windows version %q", version)
		}
		n, err := strconv.ParseUint(part, 10, 16)
		if err != nil {
			return "", fmt.Errorf("invalid Windows version %q: %w", version, err)
		}
		quad[i] = strconv.FormatUint(n, 10)
	}
	return strings.Join(quad[:], "."), nil
}

func render(input io.Reader, output io.Writer, m metadata) error {
	if m.version == "" || m.commit == "" || m.filename == "" {
		return errors.New("version, commit and filename are required")
	}
	buildTime, err := time.Parse(time.RFC3339Nano, m.buildTime)
	if err != nil {
		return fmt.Errorf("invalid build time: %w", err)
	}
	quad, err := versionQuad(m.version)
	if err != nil {
		return err
	}
	var resources map[string]json.RawMessage
	decoder := json.NewDecoder(input)
	if err := decoder.Decode(&resources); err != nil {
		return fmt.Errorf("decode resource configuration: %w", err)
	}
	if err := decoder.Decode(new(any)); err != io.EOF {
		return errors.New("resource configuration must contain exactly one JSON value")
	}
	for _, key := range []string{"RT_GROUP_ICON", "RT_MANIFEST", "RT_MESSAGETABLE", "RT_VERSION"} {
		if len(resources[key]) == 0 || string(resources[key]) == "null" {
			return fmt.Errorf("missing resource %s", key)
		}
	}
	var versions map[string]map[string]*resourceVersion
	if err := json.Unmarshal(resources["RT_VERSION"], &versions); err != nil {
		return fmt.Errorf("decode version resource: %w", err)
	}
	v := versions["#1"]["0409"]
	if v == nil || v.Fixed.Type == "" || v.Info["0000"] == nil {
		return errors.New("missing version resource #1/0409 or neutral language information")
	}
	v.Fixed.FileVersion = quad
	v.Fixed.ProductVersion = quad
	info := v.Info["0000"]
	info["CompanyName"] = m.packager
	info["FileVersion"] = m.version
	info["LegalCopyright"] = fmt.Sprintf("Copyright © 2015-%d Docker Inc.", buildTime.UTC().Year())
	info["OriginalFileName"] = m.filename
	info["ProductName"] = m.product
	info["ProductVersion"] = m.version
	info["SpecialBuild"] = m.commit
	resources["RT_VERSION"], err = json.Marshal(versions)
	if err != nil {
		return err
	}
	encoder := json.NewEncoder(output)
	encoder.SetIndent("", "  ")
	return encoder.Encode(resources)
}

func generate(config, output string, m metadata) error {
	input, err := os.Open(config)
	if err != nil {
		return err
	}
	defer input.Close()
	// Use a sibling temporary file so failure cannot leave a partial resource.
	f, err := os.CreateTemp(filepath.Dir(output), ".winres-*.json")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err := render(input, f, m); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), output)
}

func main() {
	var m metadata
	config := flag.String("config", "", "resource configuration JSON")
	output := flag.String("output", "", "generated resource JSON")
	flag.StringVar(&m.version, "version", "", "product version")
	flag.StringVar(&m.commit, "commit", "", "source revision")
	flag.StringVar(&m.product, "product", "", "product name")
	flag.StringVar(&m.packager, "packager", "", "packager name")
	flag.StringVar(&m.filename, "filename", "", "original executable filename")
	flag.StringVar(&m.buildTime, "build-time", "", "RFC3339 build time")
	flag.Parse()
	if *config == "" || *output == "" || flag.NArg() != 0 {
		fmt.Fprintln(os.Stderr, "config and output are required; positional arguments are not accepted")
		os.Exit(2)
	}
	if err := generate(*config, *output, m); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
