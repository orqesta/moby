# Orqesta integration and build conventions

This document describes how the Orqesta fork of Moby is currently assembled. It is not a guide to the upstream Docker Engine release process.

## Dependency resolution

The root Moby module and its `api`, `client`, `man` and `api/scripts/swagger-spec` modules use their own `go.mod` and `go.sum` files. Dependencies are resolved by the Go toolchain using those module definitions and checksum verification. No dependency `vendor/` tree is tracked in this fork.

Go build tools use independent checked-in Go module manifests and checksum files. Docker CLI is consumed as an official release executable, not rebuilt as a dependency module: its upstream releases intentionally do not publish a standard `go.mod`. The development and legacy integration CLI releases are selected by their official OCI manifest digests; no download/build fallback is retained.

From the root module:

```sh
go build ./...
go test ./...
```

The project's existing CI also performs platform-specific builds and validation. Ordinary compilation and tests do not require running dependency synchronization scripts or regenerating generated files.

## Runtime and system build inputs

Containerd, ctr, the Linux runc shim and runc are compiled from the checked-in native tool modules in `tools/containerd` and `tools/runc`. The Windows runhcs shim is built from its independent checked-in `tools/runhcs` module, using the hcsshim version selected by containerd. Reporting tools, the test registry and buildctl likewise use independent checked-in tool modules. All Go builds use the public module proxy and checksum database with read-only manifests.

The main Linux build and frozen-image preparation use the same dated, signed Debian Snapshot source as Protobuf generation. Non-Go source dependencies (Tini, crun and Windows container utility) are built at immutable Git commits verified by the Dockerfile frontend. Unused CRIU acquisition, legacy installers and the alternative simple Dockerfile have been removed; the supported development build is the main Dockerfile's `dev` target.

The Windows development image uses the pinned Server Core images and the same containerd and runhcs tool modules as the cross-build. The Windows CLI and Buildx are official, exact-version executables. Downloads of Git, Go, the compiler archives, CLI and Buildx are verified against committed SHA-256 values before use. The validation workflow transfers its built development image as a required artifact rather than silently rebuilding after a cache miss. BuildKit tests check a committed source lock against the root module and the standalone buildctl tool module, and request read-only Go dependency resolution.

The OpenAPI image pins the complete Python package version set observed in the validated API workflow, verifies distribution hashes with pip, and pins its Alpine packages. Redoc and the Linux OpenTelemetry collector use immutable OCI digests.

## External integration-test fixtures

BuildKit's Linux integration image and test harness are external test fixtures, not inputs to the Moby runtime build. The source checkout is locked to the full upstream commit in `build/buildkit-test.lock`; the Moby workflow does not modify it or copy its vendor tree into this repository. The upstream image itself still uses vendor-mode compilation and contains mutable tool and image inputs (including gocovmerge at latest). Its internal dependency migration is not complete. The Windows build consumes the standalone native tool modules without a redundant BuildKit checkout; Windows tests use the locked external suite.

The VM workflow uses explicit Lima configurations. AlmaLinux 8.10 has one dated image with its SHA-256 digest and no latest-image fallback. The Tumbleweed lane deliberately follows the rolling distribution to retain recent-kernel and SELinux compatibility coverage; it does not reuse a persistent image cache and installs only from the signed historical repository matching the guest's snapshot. A missing snapshot is an error. Guest RPM versions and the kernel are recorded in the job log. AlmaLinux's enabled OS repositories are explicit and signed, but their RPM versions are not frozen; Tumbleweed's source image is not an immutable committed artifact. Full fixture reproducibility would require durable immutable storage for VM images and package snapshots, which this fork does not yet provision.

The VM build receives the same read-only Go module policy as the host and development image across the sudo boundary. OS-specific packages and kernel settings are compatibility fixtures, not Go dependency acquisition alternatives.

## SwarmKit integration

The root `go.mod` declares `github.com/moby/swarmkit/v2` as a dependency and uses a single module replacement:

```go
replace github.com/moby/swarmkit/v2 => github.com/orqesta/swarmkit/v2 v2.0.0-20261112170507-cf6d063b76df
```

This preserves Moby's existing SwarmKit import path while selecting a specific, immutable source revision from the Orqesta fork. It does not yet select the latest SwarmKit fork revision. Moby also still depends directly on `github.com/docker/go-events` for its own consumers; SwarmKit's migration of its internal event transport does not eliminate those Moby usages.

## Protocol Buffers

The Protobuf schemas are contracts. Generated `.pb.go` files are checked into the repository and ordinary builds consume them without invoking generators.

The official `protoc` compiler is provisioned in the isolated generation build from a dated, signed Debian Snapshot archive. Go generators are built from the root module and its committed checksums. `make generate-files` exports only the distributed generated sources and seccomp profile and removes its temporary export directory on exit. Generation output must pass validation before this change is accepted.

## Validation boundary

A successful build or CI run demonstrates the corresponding compile and test scope. It does not establish that an Orqesta-built Docker Engine has passed end-to-end single-node or multi-node deployment tests. The newer SwarmKit event-transport changes must be integrated and validated separately.
