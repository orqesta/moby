//go:build linux

package main

import (
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 || strings.HasPrefix(args[0], "-") {
		args = append([]string{"dockerd"}, args...)
		if os.Geteuid() != 0 {
			return errors.New("default DinD daemon requires root; use an explicit rootless command instead")
		}
		socket := "unix:///var/run/docker.sock"
		if host := os.Getenv("DOCKER_HOST"); strings.HasPrefix(host, "unix://") {
			socket = host
		}
		options := []string{"--host=" + socket}
		if dir := os.Getenv("DOCKER_TLS_CERTDIR"); dir != "" {
			if err := prepareTLS(dir); err != nil {
				return err
			}
			options = append(options, "--host=tcp://0.0.0.0:2376", "--tlsverify", "--tlscacert="+filepath.Join(dir, "server/ca.pem"), "--tlscert="+filepath.Join(dir, "server/cert.pem"), "--tlskey="+filepath.Join(dir, "server/key.pem"))
		} else {
			// An empty DOCKER_TLS_CERTDIR explicitly requests the legacy non-TLS listener.
			options = append(options, "--host=tcp://0.0.0.0:2375", "--tls=false")
		}
		args = append(append(args[:1:1], options...), args[1:]...)
	}
	if args[0] == "dockerd" {
		args = append([]string{"/usr/local/bin/dind", "/usr/local/bin/docker-init", "--"}, args...)
	}
	binary, err := exec.LookPath(args[0])
	if err != nil {
		return err
	}
	return syscall.Exec(binary, args, os.Environ())
}

// prepareTLS manages certificates only when the CA private key is available.
// A user-supplied server certificate and key are verified, never replaced.
func prepareTLS(dir string) error {
	caDir := filepath.Join(dir, "ca")
	serverDir := filepath.Join(dir, "server")
	clientDir := filepath.Join(dir, "client")
	caKeyPath := filepath.Join(caDir, "key.pem")
	caCertPath := filepath.Join(caDir, "cert.pem")
	if _, err := os.Stat(caKeyPath); errors.Is(err, os.ErrNotExist) {
		if _, err := os.Stat(filepath.Join(serverDir, "cert.pem")); err == nil {
			return verifyServer(serverDir)
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if _, err := os.Stat(caCertPath); err == nil {
			return errors.New("existing CA certificate has no private key; supply server credentials")
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
	} else if err != nil {
		return err
	}
	for _, d := range []string{caDir, serverDir, clientDir} {
		if err := os.MkdirAll(d, 0700); err != nil {
			return err
		}
	}
	caKey, err := signer(caKeyPath)
	if err != nil {
		return err
	}
	ca, err := readCert(caCertPath)
	if errors.Is(err, os.ErrNotExist) {
		ca, err = certificate(pkix.Name{CommonName: "Orqesta DinD CA"}, 825*24*time.Hour)
		if err != nil {
			return err
		}
		ca.IsCA, ca.BasicConstraintsValid = true, true
		ca.KeyUsage = x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature | x509.KeyUsageCRLSign
		if err := issue(caCertPath, ca, ca, caKey.Public(), caKey); err != nil {
			return err
		}
		ca, err = readCert(caCertPath)
	}
	if err != nil {
		return err
	}
	if !ca.IsCA || time.Now().Before(ca.NotBefore) || !time.Now().Before(ca.NotAfter) {
		return errors.New("invalid or expired DinD CA certificate")
	}
	caPublic, err := x509.MarshalPKIXPublicKey(caKey.Public())
	if err != nil {
		return err
	}
	if string(caPublic) != string(ca.RawSubjectPublicKeyInfo) {
		return errors.New("DinD CA certificate does not match its private key")
	}
	for _, role := range []string{"server", "client"} {
		d := filepath.Join(dir, role)
		key, err := signer(filepath.Join(d, "key.pem"))
		if err != nil {
			return err
		}
		leaf, err := certificate(pkix.Name{CommonName: "Orqesta DinD " + role}, 365*24*time.Hour)
		if err != nil {
			return err
		}
		if leaf.NotAfter.After(ca.NotAfter) {
			leaf.NotAfter = ca.NotAfter
		}
		leaf.KeyUsage = x509.KeyUsageDigitalSignature
		if role == "server" {
			leaf.ExtKeyUsage = []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}
			if err := serverNames(leaf); err != nil {
				return err
			}
		} else {
			leaf.ExtKeyUsage = []x509.ExtKeyUsage{x509.ExtKeyUsageClientAuth}
		}
		if err := issue(filepath.Join(d, "cert.pem"), leaf, ca, key.Public(), caKey); err != nil {
			return err
		}
		if err := writePEM(filepath.Join(d, "ca.pem"), "CERTIFICATE", ca.Raw, 0644); err != nil {
			return err
		}
	}
	return verifyServer(serverDir)
}

func certificate(subject pkix.Name, lifetime time.Duration) (*x509.Certificate, error) {
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return nil, err
	}
	serial.Add(serial, big.NewInt(1))
	now := time.Now()
	return &x509.Certificate{SerialNumber: serial, Subject: subject, NotBefore: now.Add(-time.Minute), NotAfter: now.Add(lifetime)}, nil
}

func signer(path string) (crypto.Signer, error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if err != nil {
			return nil, err
		}
		der, err := x509.MarshalPKCS8PrivateKey(key)
		if err != nil {
			return nil, err
		}
		return key, writePEM(path, "PRIVATE KEY", der, 0600)
	}
	if err != nil {
		return nil, err
	}
	block, _ := pem.Decode(data)
	if block == nil {
		return nil, fmt.Errorf("invalid key PEM: %s", path)
	}
	var key any
	switch block.Type {
	case "PRIVATE KEY":
		key, err = x509.ParsePKCS8PrivateKey(block.Bytes)
	case "RSA PRIVATE KEY":
		key, err = x509.ParsePKCS1PrivateKey(block.Bytes)
	case "EC PRIVATE KEY":
		key, err = x509.ParseECPrivateKey(block.Bytes)
	default:
		return nil, fmt.Errorf("unsupported private key type: %s", block.Type)
	}
	if err != nil {
		return nil, err
	}
	s, ok := key.(crypto.Signer)
	if !ok {
		return nil, fmt.Errorf("invalid signing key: %s", path)
	}
	return s, nil
}

func readCert(path string) (*x509.Certificate, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	block, _ := pem.Decode(data)
	if block == nil || block.Type != "CERTIFICATE" {
		return nil, fmt.Errorf("invalid certificate PEM: %s", path)
	}
	return x509.ParseCertificate(block.Bytes)
}

func issue(path string, leaf, parent *x509.Certificate, public any, key crypto.Signer) error {
	der, err := x509.CreateCertificate(rand.Reader, leaf, parent, public, key)
	if err != nil {
		return err
	}
	return writePEM(path, "CERTIFICATE", der, 0644)
}

func writePEM(path, kind string, data []byte, mode os.FileMode) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".tls-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if err := file.Chmod(mode); err != nil {
		file.Close()
		return err
	}
	if err := pem.Encode(file, &pem.Block{Type: kind, Bytes: data}); err != nil {
		file.Close()
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	return os.Rename(file.Name(), path)
}

func serverNames(cert *x509.Certificate) error {
	host, err := os.Hostname()
	if err != nil {
		return err
	}
	cert.DNSNames = []string{"docker", "localhost", host, strings.SplitN(host, ".", 2)[0]}
	addresses, err := net.InterfaceAddrs()
	if err != nil {
		return err
	}
	for _, address := range addresses {
		if ip, _, err := net.ParseCIDR(address.String()); err == nil {
			cert.IPAddresses = append(cert.IPAddresses, ip)
		}
	}
	for _, value := range strings.Split(os.Getenv("DOCKER_TLS_SAN"), ",") {
		value = strings.TrimSpace(value)
		if value == "" {
			continue
		}
		kind, name, ok := strings.Cut(value, ":")
		if !ok || name == "" {
			return fmt.Errorf("invalid DOCKER_TLS_SAN entry: %q", value)
		}
		switch kind {
		case "DNS":
			cert.DNSNames = append(cert.DNSNames, name)
		case "IP":
			ip := net.ParseIP(name)
			if ip == nil {
				return fmt.Errorf("invalid DOCKER_TLS_SAN IP: %q", name)
			}
			cert.IPAddresses = append(cert.IPAddresses, ip)
		default:
			return fmt.Errorf("unsupported DOCKER_TLS_SAN type: %q", kind)
		}
	}
	return nil
}

func verifyServer(dir string) error {
	pair, err := tls.LoadX509KeyPair(filepath.Join(dir, "cert.pem"), filepath.Join(dir, "key.pem"))
	if err != nil {
		return err
	}
	leaf, err := x509.ParseCertificate(pair.Certificate[0])
	if err != nil {
		return err
	}
	data, err := os.ReadFile(filepath.Join(dir, "ca.pem"))
	if err != nil {
		return err
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(data) {
		return errors.New("invalid DinD server trust store")
	}
	intermediates := x509.NewCertPool()
	for _, der := range pair.Certificate[1:] {
		cert, err := x509.ParseCertificate(der)
		if err != nil {
			return err
		}
		intermediates.AddCert(cert)
	}
	_, err = leaf.Verify(x509.VerifyOptions{Roots: roots, Intermediates: intermediates, KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}})
	return err
}
