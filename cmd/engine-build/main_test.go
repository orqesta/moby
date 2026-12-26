package main

import (
	"strings"
	"testing"
)

func TestBuildPolicy(t *testing.T) {
	for _, tc := range []struct {
		name, mode, os, arch, arm, component string
		flags, want, absent                  string
	}{
		{"static daemon", "static", "linux", "amd64", "", "dockerd", "", "netgo", "-buildmode=pie"},
		{"static proxy", "static", "linux", "amd64", "", "docker-proxy", "", "CGO_ENABLED=0", "-buildmode=pie"},
		{"dynamic daemon", "dynamic", "linux", "amd64", "", "dockerd", "", "-buildmode=pie", "static_build"},
		{"race", "dynamic", "linux", "amd64", "", "dockerd", "-race", "-race", "-buildmode=pie"},
		{"windows", "static", "windows", "amd64", "", "dockerd", "", "dockerd.exe", "netgo"},
		{"windows dynamic", "dynamic", "windows", "amd64", "", "dockerd", "", "-buildmode=pie", "netgo"},
		{"armv5", "static", "linux", "arm", "5,softfloat", "dockerd", "", "CGO_LDFLAGS=-latomic", "-buildmode=pie"},
		{"armv6", "static", "linux", "arm", "6", "dockerd", "", "-march=armv6", "-latomic"},
		{"armv7", "static", "linux", "arm", "7", "dockerd", "", "-march=armv7-a", "-latomic"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			p := policy{mode: tc.mode, out: "out", flags: strings.Fields(tc.flags), version: "29.0.0", commit: "abc", built: "2026-12-26T00:00:00Z"}
			args, env, err := p.buildArgs(target{GOOS: tc.os, GOARCH: tc.arch, GOARM: tc.arm, GOHOSTOS: "linux", GOHOSTARCH: "amd64"}, tc.component)
			if err != nil {
				t.Fatal(err)
			}
			all := strings.Join(append(args, env...), " ")
			if !strings.Contains(all, tc.want) || strings.Contains(all, tc.absent) {
				t.Fatalf("unexpected arguments: %s", all)
			}
		})
	}
}

func TestInvalidTargets(t *testing.T) {
	p := policy{mode: "dynamic"}
	for _, target := range []target{{GOOS: "darwin", GOARCH: "arm64"}, {GOOS: "linux", GOARCH: "arm", GOARM: "4"}} {
		if _, _, err := p.buildArgs(target, "dockerd"); err == nil {
			t.Fatalf("accepted %+v", target)
		}
	}
}

func TestMetadata(t *testing.T) {
	for input, want := range map[string]string{"": "dev", "refs/tags/docker-v29.0.0": "29.0.0", "refs/tags/v29.0.0": "29.0.0", "refs/heads/feature/build": "feature-build", "refs/pull/42/merge": "pr-42"} {
		if got := versionName(input); got != want {
			t.Fatalf("%q: %q, want %q", input, got, want)
		}
	}
	p := policy{mode: "static", debug: true, product: "Engine with spaces", version: "29.0.0", commit: "abc"}
	flags, err := p.linkFlags()
	if err != nil || !strings.Contains(flags, "ProductName=Engine with spaces'") || strings.Contains(flags, "-w ") || !strings.Contains(flags, "-extldflags -static") {
		t.Fatalf("%s, %v", flags, err)
	}
	p.product = `both ' and "`
	if _, err := p.linkFlags(); err == nil {
		t.Fatal("accepted unrepresentable linker value")
	}
}
