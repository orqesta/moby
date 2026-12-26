// Command engine-build owns the platform-specific build policy for dockerd and docker-proxy.
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type target struct {
	GOOS, GOARCH, GOARM, GOHOSTOS, GOHOSTARCH, PKG_CONFIG string
}

type policy struct {
	mode, component, out, compiler                               string
	version, commit, built, platform, product, license, packager string
	debug                                                        bool
	tags, flags                                                  []string
	extraLD                                                      string
}

func versionName(s string) string {
	if s == "" {
		return "dev"
	}
	for _, prefix := range []string{"refs/tags/docker-v", "refs/tags/v", "refs/tags/"} {
		if strings.HasPrefix(s, prefix) {
			return strings.TrimPrefix(s, prefix)
		}
	}
	if strings.HasPrefix(s, "refs/heads/") {
		return regexp.MustCompile(`/+`).ReplaceAllString(strings.TrimPrefix(s, "refs/heads/"), "-")
	}
	if strings.HasPrefix(s, "refs/pull/") {
		return "pr-" + regexp.MustCompile(`[0-9]+`).FindString(s)
	}
	return s
}

func capture(name string, args ...string) (string, error) {
	b, err := exec.Command(name, args...).Output()
	if err != nil {
		return "", fmt.Errorf("%s %v: %w", name, args, err)
	}
	return strings.TrimSpace(string(b)), nil
}

func run(env []string, name string, args ...string) error {
	cmd := exec.Command(name, args...)
	cmd.Env = append(os.Environ(), env...)
	cmd.Stdout, cmd.Stderr, cmd.Stdin = os.Stdout, os.Stderr, os.Stdin
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("%s %v: %w", name, args, err)
	}
	return nil
}

func quote(s string) (string, error) {
	if !strings.Contains(s, "'") {
		return "'" + s + "'", nil
	}
	if !strings.Contains(s, `"`) {
		return `"` + s + `"`, nil
	}
	return "", errors.New("linker metadata contains both quote types")
}

func (p policy) linkFlags() (string, error) {
	var flags []string
	if !p.debug {
		flags = append(flags, "-w")
	}
	for _, v := range []struct{ name, value string }{
		{"Version", p.version}, {"GitCommit", p.commit}, {"BuildTime", p.built},
		{"PlatformName", p.platform}, {"ProductName", p.product}, {"DefaultProductLicense", p.license},
	} {
		q, err := quote("github.com/moby/moby/v2/dockerversion." + v.name + "=" + v.value)
		if err != nil {
			return "", err
		}
		flags = append(flags, "-X", q)
	}
	if p.mode == "static" {
		flags = append(flags, "-extldflags", "-static")
	}
	if p.extraLD != "" {
		flags = append(flags, p.extraLD)
	}
	return strings.Join(flags, " "), nil
}

func (p policy) buildArgs(t target, name string) ([]string, []string, error) {
	if p.mode != "static" && p.mode != "dynamic" {
		return nil, nil, fmt.Errorf("invalid build mode %q", p.mode)
	}
	if t.GOOS != "linux" && t.GOOS != "windows" {
		return nil, nil, fmt.Errorf("unsupported engine target %s/%s", t.GOOS, t.GOARCH)
	}
	if name != "dockerd" && (name != "docker-proxy" || t.GOOS != "linux") {
		return nil, nil, fmt.Errorf("invalid component %q for %s", name, t.GOOS)
	}
	tags := []string{"grpcnotrace", "nri_no_wasm"}
	if p.mode == "static" {
		tags = append(tags, "osusergo", "static_build")
		if t.GOOS == "linux" {
			tags = append(tags, "netgo")
		}
	}
	for _, tag := range p.tags {
		if t.GOOS != "windows" || tag != "netgo" {
			tags = append(tags, tag)
		}
	}
	args := append([]string{"build", "-mod=readonly"}, p.flags...)
	if p.mode == "dynamic" && !strings.Contains(" "+strings.Join(p.flags, " ")+" ", " -race ") && !strings.HasPrefix(t.GOARCH, "mips") && t.GOARCH != "ppc64" {
		args = append(args, "-buildmode=pie")
	}
	ld, err := p.linkFlags()
	if err != nil {
		return nil, nil, err
	}
	gc := ""
	if p.debug {
		gc = "all=-N -l"
	}
	filename := name
	if t.GOOS == "windows" {
		filename += ".exe"
	}
	args = append(args, "-tags", strings.Join(tags, " "), "-ldflags", ld, "-gcflags="+gc, "-o", filepath.Join(p.out, filename), "./cmd/"+name)
	var env []string
	if name == "docker-proxy" && p.mode == "static" {
		env = append(env, "CGO_ENABLED=0")
	}
	if t.GOOS == "linux" && t.GOARCH == "arm" {
		arm := strings.Split(t.GOARM, ",")[0]
		march := map[string]string{"5": "armv5t", "6": "armv6", "7": "armv7-a"}[arm]
		if march == "" {
			return nil, nil, fmt.Errorf("unsupported GOARM %q", t.GOARM)
		}
		cflags := os.Getenv("CGO_CFLAGS")
		if t.GOOS != t.GOHOSTOS || t.GOARCH != t.GOHOSTARCH {
			cflags = "-march=" + march
			env = append(env, "CGO_CXXFLAGS="+cflags)
		}
		if arm == "5" {
			cflags += " -Wno-atomic-alignment"
			env = append(env, "CGO_LDFLAGS=-latomic")
		}
		if cflags != "" {
			env = append(env, "CGO_CFLAGS="+strings.TrimSpace(cflags))
		}
	}
	return args, env, nil
}

func (p policy) build() error {
	if p.out == "" || (p.compiler != "go" && p.compiler != "xx-go") {
		return errors.New("explicit output and supported compiler (go or xx-go) required")
	}
	if p.component != "engine" && p.component != "proxy" {
		return fmt.Errorf("invalid component %q", p.component)
	}
	s, err := capture(p.compiler, "env", "-json", "GOOS", "GOARCH", "GOARM", "GOHOSTOS", "GOHOSTARCH", "PKG_CONFIG")
	if err != nil {
		return err
	}
	var t target
	if err := json.Unmarshal([]byte(s), &t); err != nil {
		return err
	}
	if t.GOOS == "linux" && p.component == "engine" && os.Getenv("EXCLUDE_AUTO_BUILDTAG_JOURNALD") == "" {
		if err := run(nil, t.PKG_CONFIG, "--exists", "libsystemd"); err != nil {
			return fmt.Errorf("journald build requires libsystemd: %w", err)
		}
		p.tags = append(p.tags, "journald")
	}
	if p.commit == "" {
		p.commit, err = capture("git", "rev-parse", "HEAD")
		if err != nil {
			return err
		}
		status, err := capture("git", "status", "--porcelain", "--untracked-files=no")
		if err != nil {
			return err
		}
		if status != "" {
			p.commit += "-unsupported"
			fmt.Fprintln(os.Stderr, status)
		}
	}
	names := []string{"dockerd"}
	if t.GOOS == "linux" {
		names = append(names, "docker-proxy")
	}
	if p.component == "proxy" {
		names = []string{"docker-proxy"}
	}
	for _, name := range names {
		args, env, err := p.buildArgs(t, name)
		if err != nil {
			return err
		}
		if t.GOOS == "windows" {
			for _, tool := range []string{"go-winres", "wrestool"} {
				if _, err := exec.LookPath(tool); err != nil {
					return err
				}
			}
			if err := run(nil, "go", "run", "-mod=readonly", "./cmd/dockerd/winresources/generate", "-config", "./cmd/dockerd/winresources/resource-config.json", "-output", "./cmd/dockerd/winresources/winres.json", "-version", p.version, "-commit", p.commit, "-product", p.product, "-packager", p.packager, "-filename", "dockerd.exe", "-build-time", p.built); err != nil {
				return err
			}
			if err := run(nil, p.compiler, "generate", "-mod=readonly", "-v", "./cmd/dockerd"); err != nil {
				return err
			}
		}
		if err := os.MkdirAll(p.out, 0755); err != nil {
			return err
		}
		if err := run(env, p.compiler, args...); err != nil {
			return err
		}
		if t.GOOS == "windows" {
			resources, err := capture("wrestool", "-l", filepath.Join(p.out, "dockerd.exe"))
			if err != nil {
				return err
			}
			if !strings.Contains(resources, "--type=") {
				return errors.New("Windows resource verification failed")
			}
		}
	}
	return nil
}

func main() {
	var p policy
	flag.StringVar(&p.mode, "mode", "", "static or dynamic")
	flag.StringVar(&p.component, "component", "engine", "engine (daemon and Linux proxy) or proxy")
	flag.StringVar(&p.out, "out", "", "output directory")
	flag.StringVar(&p.compiler, "compiler", "", "go or xx-go")
	flag.Parse()
	p.version = versionName(os.Getenv("VERSION"))
	p.commit, p.platform, p.product, p.license, p.packager = os.Getenv("DOCKER_GITCOMMIT"), os.Getenv("PLATFORM"), os.Getenv("PRODUCT"), os.Getenv("DEFAULT_PRODUCT_LICENSE"), os.Getenv("PACKAGER_NAME")
	p.debug, p.tags, p.flags, p.extraLD = os.Getenv("DOCKER_DEBUG") != "", strings.Fields(os.Getenv("DOCKER_BUILDTAGS")), strings.Fields(os.Getenv("BUILDFLAGS")), os.Getenv("DOCKER_LDFLAGS")
	built := time.Now()
	if epoch := os.Getenv("SOURCE_DATE_EPOCH"); epoch != "" {
		n, err := strconv.ParseInt(epoch, 10, 64)
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		built = time.Unix(n, 0)
	}
	p.built = built.UTC().Format(time.RFC3339Nano)
	if flag.NArg() != 0 {
		fmt.Fprintln(os.Stderr, "unexpected positional arguments")
		os.Exit(2)
	}
	if err := p.build(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
