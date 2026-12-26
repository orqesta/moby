package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

type imageEntry struct {
	Source   string `json:"source"`
	Tag      string `json:"tag"`
	Platform string `json:"platform"`
}

type platform struct {
	os, arch, variant string
}

var digestRef = regexp.MustCompile(`^[a-z0-9][a-z0-9._/-]*@sha256:[0-9a-f]{64}$`)
var taggedRef = regexp.MustCompile(`^[a-z0-9][a-z0-9._/-]*:[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$`)

func parsePlatform(s string) (platform, error) {
	parts := strings.Split(s, "/")
	if len(parts) < 2 || len(parts) > 3 || parts[0] != "linux" || parts[1] == "" {
		return platform{}, fmt.Errorf("invalid Linux platform %q", s)
	}
	p := platform{os: parts[0], arch: parts[1]}
	if len(parts) == 3 {
		if parts[2] == "" {
			return platform{}, fmt.Errorf("empty platform variant in %q", s)
		}
		p.variant = parts[2]
	}
	switch p.arch {
	case "arm":
		if p.variant != "v5" && p.variant != "v6" && p.variant != "v7" {
			return platform{}, fmt.Errorf("ARM platform requires an explicit supported variant: %q", s)
		}
	case "arm64":
		if p.variant != "" && p.variant != "v8" {
			return platform{}, fmt.Errorf("unsupported arm64 variant: %q", s)
		}
	case "amd64", "ppc64le", "s390x", "riscv64", "386":
		if p.variant != "" {
			return platform{}, fmt.Errorf("unsupported platform variant: %q", s)
		}
	default:
		return platform{}, fmt.Errorf("unsupported architecture: %q", s)
	}
	return p, nil
}

func readLock(r io.Reader) ([]imageEntry, error) {
	var entries []imageEntry
	d := json.NewDecoder(r)
	d.DisallowUnknownFields()
	if err := d.Decode(&entries); err != nil {
		return nil, fmt.Errorf("decode frozen image lock: %w", err)
	}
	if err := d.Decode(new(any)); err != io.EOF {
		return nil, errors.New("frozen image lock must contain exactly one JSON value")
	}
	if len(entries) == 0 {
		return nil, errors.New("empty frozen image lock")
	}
	seen := make(map[string]bool)
	for _, e := range entries {
		if !digestRef.MatchString(e.Source) || !taggedRef.MatchString(e.Tag) {
			return nil, fmt.Errorf("image source must be digest-pinned and destination explicitly tagged: %+v", e)
		}
		if seen[e.Tag] {
			return nil, fmt.Errorf("duplicate destination tag %q", e.Tag)
		}
		seen[e.Tag] = true
		if e.Platform != "target" {
			if _, err := parsePlatform(e.Platform); err != nil {
				return nil, err
			}
		}
	}
	return entries, nil
}

func (e imageEntry) selectPlatform(target platform) (platform, error) {
	if e.Platform == "target" {
		return target, nil
	}
	return parsePlatform(e.Platform)
}

// writeArchive never replaces an existing artifact with a partial download.
func writeArchive(path string, write func(io.Writer) error) error {
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".frozen-*.tar")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	defer f.Close()
	if err := write(f); err != nil {
		return err
	}
	if err := f.Chmod(0644); err != nil {
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(f.Name(), path)
}
