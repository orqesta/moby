package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestVersionQuad(t *testing.T) {
	for _, tc := range []struct{ input, want string }{
		{"dev", "0.0.0.0"}, {"pr-123", "0.0.0.0"}, {"29", "29.0.0.0"},
		{"29.1", "29.1.0.0"}, {"29.01.002-rc.1", "29.1.2.0"},
		{"29.1.2.3", "29.1.2.3"}, {"29.1.2.", "29.1.2.0"},
	} {
		t.Run(tc.input, func(t *testing.T) {
			got, err := versionQuad(tc.input)
			if err != nil || got != tc.want {
				t.Fatalf("versionQuad(%q) = %q, %v; want %q", tc.input, got, err, tc.want)
			}
		})
	}
	for _, bad := range []string{"1..2", "1.2.3.4.5", "65536.0.0"} {
		if _, err := versionQuad(bad); err == nil {
			t.Fatalf("accepted invalid version %q", bad)
		}
	}
}

func TestRender(t *testing.T) {
	input, err := os.ReadFile("../resource-config.json")
	if err != nil {
		t.Fatal(err)
	}
	m := metadata{version: "29.1.2-rc.1", commit: "abc123", product: `Engine "Test"`, packager: "A\\B", filename: "dockerd.exe", buildTime: "2026-12-26T07:12:00Z"}
	var out bytes.Buffer
	if err := render(bytes.NewReader(input), &out, m); err != nil {
		t.Fatal(err)
	}
	var original, actual map[string]any
	if err := json.Unmarshal(input, &original); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(out.Bytes(), &actual); err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"RT_GROUP_ICON", "RT_MANIFEST", "RT_MESSAGETABLE"} {
		if !reflect.DeepEqual(original[key], actual[key]) {
			t.Fatalf("static resource %s changed", key)
		}
	}
	version := actual["RT_VERSION"].(map[string]any)["#1"].(map[string]any)["0409"].(map[string]any)
	fixed := version["fixed"].(map[string]any)
	if fixed["file_version"] != "29.1.2.0" || fixed["product_version"] != "29.1.2.0" || fixed["type"] != "Unknown" {
		t.Fatalf("unexpected fixed version: %v", fixed)
	}
	want := map[string]any{"CompanyName": m.packager, "FileVersion": m.version, "LegalCopyright": "Copyright © 2015-2026 Docker Inc.", "OriginalFileName": m.filename, "ProductName": m.product, "ProductVersion": m.version, "SpecialBuild": m.commit}
	if got := version["info"].(map[string]any)["0000"]; !reflect.DeepEqual(got, want) {
		t.Fatalf("version information: got %v; want %v", got, want)
	}
	var again bytes.Buffer
	if err := render(bytes.NewReader(input), &again, m); err != nil || !bytes.Equal(out.Bytes(), again.Bytes()) {
		t.Fatalf("generation is not reproducible: %v", err)
	}
}

func TestInvalidInputDoesNotReplaceOutput(t *testing.T) {
	dir := t.TempDir()
	output := filepath.Join(dir, "winres.json")
	if err := os.WriteFile(output, []byte("previous"), 0600); err != nil {
		t.Fatal(err)
	}
	m := metadata{version: "29.1.2", commit: "abc123", filename: "dockerd.exe", buildTime: "2026-12-26T07:12:00Z"}
	for _, input := range []string{`{}`, `{"RT_GROUP_ICON":{},"RT_MANIFEST":{},"RT_MESSAGETABLE":{},"RT_VERSION":{}}`, `{} {}`, `not JSON`} {
		config := filepath.Join(dir, "config.json")
		if err := os.WriteFile(config, []byte(input), 0600); err != nil {
			t.Fatal(err)
		}
		if err := generate(config, output, m); err == nil {
			t.Fatalf("accepted %s", input)
		}
		got, err := os.ReadFile(output)
		if err != nil || string(got) != "previous" {
			t.Fatalf("existing output changed: %q, %v", got, err)
		}
	}
	files, err := filepath.Glob(filepath.Join(dir, ".winres-*.json"))
	if err != nil || len(files) != 0 {
		t.Fatalf("temporary resources remain: %v, %v", files, err)
	}
	if err := render(strings.NewReader("{}"), &bytes.Buffer{}, metadata{}); err == nil {
		t.Fatal("accepted missing metadata")
	}
}
