//go:build linux

package main

import (
	"bytes"
	"crypto/tls"
	"crypto/x509"
	"os"
	"path/filepath"
	"testing"
)

func TestPrepareTLS(t *testing.T) {
	t.Setenv("DOCKER_TLS_SAN", "DNS:engine.example,IP:192.0.2.10")
	dir := t.TempDir()
	if err := prepareTLS(dir); err != nil {
		t.Fatal(err)
	}
	ca, err := readCert(filepath.Join(dir, "ca/cert.pem"))
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AddCert(ca)
	for _, role := range []string{"server", "client"} {
		keyPath := filepath.Join(dir, role, "key.pem")
		pair, err := tls.LoadX509KeyPair(filepath.Join(dir, role, "cert.pem"), keyPath)
		if err != nil {
			t.Fatal(err)
		}
		cert, err := x509.ParseCertificate(pair.Certificate[0])
		if err != nil {
			t.Fatal(err)
		}
		usage := x509.ExtKeyUsageClientAuth
		name := ""
		if role == "server" {
			usage = x509.ExtKeyUsageServerAuth
			name = "engine.example"
		}
		if _, err := cert.Verify(x509.VerifyOptions{Roots: roots, KeyUsages: []x509.ExtKeyUsage{usage}, DNSName: name}); err != nil {
			t.Fatal(err)
		}
		info, err := os.Stat(keyPath)
		if err != nil {
			t.Fatal(err)
		}
		if info.Mode().Perm() != 0600 {
			t.Fatalf("unexpected key mode %v", info.Mode())
		}
	}
	old, err := os.ReadFile(filepath.Join(dir, "ca/cert.pem"))
	if err != nil {
		t.Fatal(err)
	}
	if err := prepareTLS(dir); err != nil {
		t.Fatal(err)
	}
	newCA, err := os.ReadFile(filepath.Join(dir, "ca/cert.pem"))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(old, newCA) {
		t.Fatal("CA unexpectedly changed")
	}
	if err := os.Remove(filepath.Join(dir, "ca/key.pem")); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(filepath.Join(dir, "server/cert.pem"))
	if err != nil {
		t.Fatal(err)
	}
	if err := prepareTLS(dir); err != nil {
		t.Fatal(err)
	}
	after, err := os.ReadFile(filepath.Join(dir, "server/cert.pem"))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, after) {
		t.Fatal("external credentials changed")
	}
}

func TestInvalidSAN(t *testing.T) {
	t.Setenv("DOCKER_TLS_SAN", "IP:invalid")
	if err := prepareTLS(t.TempDir()); err == nil {
		t.Fatal("invalid SAN accepted")
	}
}
