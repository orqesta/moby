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

Containerd, ctr, the Linux runc shim and runc are compiled from the checked-in native tool modules in `tools/containerd` and `tools/runc`. The Windows runhcs shim is built using the verified hcsshim module selected by containerd, with that upstream module's own Go manifests. All Go builds use the public module proxy and checksum database with read-only manifests.

The main Linux build and frozen-image preparation use the same dated, signed Debian Snapshot source as Protobuf generation. Non-Go source dependencies (Tini, crun and Windows container utility) are built at immutable Git commits verified by the Dockerfile frontend. Unused CRIU acquisition, legacy installers and the alternative simple Dockerfile have been removed; the supported development build is the main Dockerfile's `dev` target.

The Windows development image uses the pinned Server Core images and the same containerd module and hcsshim source as the cross-build. The Windows CLI and Buildx are official, exact-version executables. The compiler source archives use a fixed commit. The validation workflow transfers its built development image as a required artifact rather than silently rebuilding after a cache miss. BuildKit tests select the commit derived from the root module and request read-only Go dependency resolution.

The OpenAPI image pins the complete Python package version set observed in the validated API workflow and its Alpine packages. The remaining archive hashes and reporting-tool module checksums must be integrated before acceptance; no checksum is synthesized or guessed.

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
