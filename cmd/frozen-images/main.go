// Command frozen-images acquires the digest-locked integration test images
// and produces a Docker-loadable archive during the image build.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"

	"github.com/google/go-containerregistry/pkg/authn"
	"github.com/google/go-containerregistry/pkg/name"
	v1 "github.com/google/go-containerregistry/pkg/v1"
	"github.com/google/go-containerregistry/pkg/v1/remote"
	"github.com/google/go-containerregistry/pkg/v1/tarball"
	"github.com/google/go-containerregistry/pkg/v1/types"
)

func resolveImages(ctx context.Context, entries []imageEntry, target platform) (map[name.Tag]v1.Image, error) {
	images := make(map[name.Tag]v1.Image, len(entries))
	seen := make(map[string]bool, len(entries))
	for _, e := range entries {
		ref, err := name.NewDigest(e.Source)
		if err != nil {
			return nil, err
		}
		tag, err := name.NewTag(e.Tag)
		if err != nil {
			return nil, err
		}
		if seen[tag.Name()] {
			return nil, fmt.Errorf("duplicate normalized destination tag %s", tag.Name())
		}
		seen[tag.Name()] = true
		p, err := e.selectPlatform(target)
		if err != nil {
			return nil, err
		}
		img, err := remote.Image(ref, remote.WithContext(ctx), remote.WithAuth(authn.Anonymous), remote.WithPlatform(v1.Platform{OS: p.os, Architecture: p.arch, Variant: p.variant}))
		if err != nil {
			return nil, fmt.Errorf("resolve %s: %w", e.Source, err)
		}
		cfg, err := img.ConfigFile()
		if err != nil {
			return nil, fmt.Errorf("read configuration of %s: %w", e.Source, err)
		}
		if cfg.OS != p.os || cfg.Architecture != p.arch || (p.variant != "" && cfg.Variant != "" && cfg.Variant != p.variant) {
			return nil, fmt.Errorf("image %s has platform %s/%s/%s, expected %s/%s/%s", e.Source, cfg.OS, cfg.Architecture, cfg.Variant, p.os, p.arch, p.variant)
		}
		manifest, err := img.Manifest()
		if err != nil {
			return nil, err
		}
		if len(manifest.Config.URLs) != 0 {
			return nil, fmt.Errorf("external configuration URLs are not permitted: %s", e.Source)
		}
		for _, layer := range manifest.Layers {
			// The integration fixtures contain distributable Linux layers.
			// Do not accept foreign layers or alternate download URLs.
			if len(layer.URLs) != 0 || (layer.MediaType != types.OCILayer && layer.MediaType != types.DockerLayer) {
				return nil, fmt.Errorf("unsupported layer %s (%s) in %s", layer.Digest, layer.MediaType, e.Source)
			}
		}
		images[tag] = img
	}
	return images, nil
}

func run(ctx context.Context, lockPath, targetPlatform, output string) error {
	if lockPath == "" || targetPlatform == "" || output == "" {
		return errors.New("lock, platform and output are required")
	}
	target, err := parsePlatform(targetPlatform)
	if err != nil {
		return err
	}
	f, err := os.Open(lockPath)
	if err != nil {
		return err
	}
	defer f.Close()
	entries, err := readLock(f)
	if err != nil {
		return err
	}
	images, err := resolveImages(ctx, entries, target)
	if err != nil {
		return err
	}
	return writeArchive(output, func(w io.Writer) error {
		return tarball.MultiWrite(images, w)
	})
}

func main() {
	lock := flag.String("lock", "", "digest-locked JSON fixture inventory")
	platform := flag.String("platform", "", "explicit target Linux platform")
	output := flag.String("output", "", "output Docker image archive")
	flag.Parse()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if flag.NArg() != 0 {
		fmt.Fprintln(os.Stderr, "unexpected positional arguments")
		os.Exit(2)
	}
	if err := run(ctx, *lock, *platform, *output); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
