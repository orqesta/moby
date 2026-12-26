package main

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestReadLock(t *testing.T) {
	const ref = `busybox@sha256:95cf004f559831017cdf4628aaf1bb30133677be8702a8c5f2994629f637a209`
	valid := `{"source":"` + ref + `","tag":"busybox:latest","platform":"target"}`
	entries, err := readLock(strings.NewReader("[" + valid + "]"))
	if err != nil || len(entries) != 1 || entries[0].Source != ref {
		t.Fatalf("readLock = %v, %v", entries, err)
	}
	for _, bad := range []string{
		`[]`, `null`, `[` + valid + `] {}`, `[` + valid + `,` + valid + `]`,
		`[{"source":"busybox:latest","tag":"busybox:latest","platform":"target"}]`,
		`[{"source":"` + ref + `","tag":"busybox","platform":"target"}]`,
		`[{"source":"` + ref + `","tag":"busybox:latest","platform":"linux/arm"}]`,
		`[{"source":"` + ref + `","tag":"busybox:latest","platform":"target","extra":1}]`,
	} {
		if _, err := readLock(strings.NewReader(bad)); err == nil {
			t.Errorf("accepted invalid lock %s", bad)
		}
	}
}

func TestPlatform(t *testing.T) {
	for _, name := range []string{"linux/amd64", "linux/arm/v5", "linux/arm/v6", "linux/arm/v7", "linux/arm64", "linux/arm64/v8", "linux/ppc64le", "linux/s390x"} {
		p, err := parsePlatform(name)
		if err != nil {
			t.Fatal(err)
		}
		got, err := (imageEntry{Platform: "target"}).selectPlatform(p)
		if err != nil || got != p {
			t.Fatalf("target %s: %v, %v", name, got, err)
		}
		got, err = (imageEntry{Platform: "linux/arm/v7"}).selectPlatform(p)
		if err != nil || got != (platform{"linux", "arm", "v7"}) {
			t.Fatalf("foreign platform: %v, %v", got, err)
		}
	}
	for _, bad := range []string{"", "windows/amd64", "linux/arm", "linux/arm/v4", "linux/arm64/", "linux/mystery", "linux/amd64/v9"} {
		if _, err := parsePlatform(bad); err == nil {
			t.Errorf("accepted invalid platform %s", bad)
		}
	}
}

func TestWriteArchive(t *testing.T) {
	path := filepath.Join(t.TempDir(), "images", "images.tar")
	if err := writeArchive(path, func(w io.Writer) error {
		_, err := io.WriteString(w, "complete")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	failure := errors.New("download failed")
	if err := writeArchive(path, func(w io.Writer) error {
		if _, err := io.WriteString(w, "partial"); err != nil {
			return err
		}
		return failure
	}); !errors.Is(err, failure) {
		t.Fatalf("expected failure, got %v", err)
	}
	data, err := os.ReadFile(path)
	if err != nil || string(data) != "complete" {
		t.Fatalf("artifact changed: %q, %v", data, err)
	}
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0644 {
		t.Fatalf("artifact permissions: %v, %v", info, err)
	}
	files, err := filepath.Glob(filepath.Join(filepath.Dir(path), ".frozen-*.tar"))
	if err != nil || len(files) != 0 {
		t.Fatalf("temporary files remain: %v, %v", files, err)
	}
}
