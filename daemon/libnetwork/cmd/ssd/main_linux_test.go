package main

import (
	"net/netip"
	"strings"
	"testing"

	"github.com/moby/moby/api/types/network"
)

func TestCompareBackends(t *testing.T) {
	a := netip.MustParseAddr("10.0.0.2")
	b := netip.MustParseAddr("10.0.0.3")
	want := backends{1: {a: true}}
	if err := compareBackends(want, backends{1: {a: true}}); err != nil {
		t.Fatal(err)
	}
	for _, got := range []backends{{}, {1: {b: true}}, {1: {a: true}, 2: {b: true}}} {
		if err := compareBackends(want, got); err == nil {
			t.Fatalf("expected mismatch for %v", got)
		}
	}
}

func TestPublishedPort(t *testing.T) {
	port, protocol, err := publishedPort("8080:80/TCP")
	if err != nil || port != "8080" || protocol != "tcp" {
		t.Fatalf("port=%q protocol=%q err=%v", port, protocol, err)
	}
	for _, value := range []string{"8080", "0:80/tcp", "8080:80/bad", "65536:80/tcp"} {
		if _, _, err := publishedPort(value); err == nil {
			t.Fatalf("expected rejection of %q", value)
		}
	}
}

func TestGossipHash(t *testing.T) {
	a := network.Task{Name: "a", EndpointIP: netip.MustParseAddr("10.0.0.2")}
	b := network.Task{Name: "b", EndpointIP: netip.MustParseAddr("10.0.0.3")}
	svc := network.ServiceInfo{VIP: netip.MustParseAddr("10.0.0.1"), LocalLBIndex: 1, Tasks: []network.Task{a, b}}
	h1, err := gossipHash(map[string]network.ServiceInfo{"service": svc})
	if err != nil {
		t.Fatal(err)
	}
	svc.LocalLBIndex = 99
	svc.Tasks = []network.Task{b, a}
	h2, err := gossipHash(map[string]network.ServiceInfo{"service": svc})
	if err != nil || h1 != h2 {
		t.Fatalf("hash should ignore local LB index and task order: %s %s %v", h1, h2, err)
	}
	svc.Tasks = []network.Task{b}
	h3, err := gossipHash(map[string]network.ServiceInfo{"service": svc})
	if err != nil || h1 == h3 {
		t.Fatalf("hash should change when a task disappears: %s %s %v", h1, h3, err)
	}
}

func TestImageReference(t *testing.T) {
	a := "registry.example/ssd@sha256:" + strings.Repeat("a", 64)
	b := "registry.example/ssd@sha256:" + strings.Repeat("b", 64)
	other := "registry.example/other@sha256:" + strings.Repeat("a", 64)
	for _, tc := range []struct {
		name       string
		configured string
		digests    []string
		want       string
	}{
		{"tag", "registry.example/ssd:release", []string{a, other}, a},
		{"digest", a, []string{a, b}, a},
		{"duplicate", "registry.example/ssd:release", []string{a, a}, a},
		{"wrong repository", "registry.example/ssd:release", []string{other}, ""},
		{"unpublished", "registry.example/ssd:local", nil, ""},
		{"ambiguous", "registry.example/ssd:release", []string{a, b}, ""},
		{"wrong digest", a, []string{b}, ""},
		{"invalid digest", "registry.example/ssd:release", []string{"registry.example/ssd@sha256:123"}, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := imageReference(tc.configured, tc.digests)
			if tc.want == "" {
				if err == nil {
					t.Fatalf("expected rejection, got %q", got)
				}
				return
			}
			if err != nil || got != tc.want {
				t.Fatalf("got %q, want %q: %v", got, tc.want, err)
			}
		})
	}
}
