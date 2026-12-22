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

func TestValidateImage(t *testing.T) {
	digest := strings.Repeat("a", 64)
	if err := validateImage("registry.example/ssd@sha256:" + digest); err != nil {
		t.Fatal(err)
	}
	for _, value := range []string{"ssd:latest", "@sha256:" + digest, "ssd@sha256:123", "ssd@sha256:" + strings.Repeat("z", 64)} {
		if err := validateImage(value); err == nil {
			t.Fatalf("expected rejection of %q", value)
		}
	}
}
