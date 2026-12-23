# Orqesta integration and build conventions

This document describes how the Orqesta fork of Moby is currently assembled. It is not a guide to the upstream Docker Engine release process.

## Dependency resolution

The root Moby module and its `api`, `client`, `man` and `api/scripts/swagger-spec` modules use their own `go.mod` and `go.sum` files. Dependencies are resolved by the Go toolchain using those module definitions and checksum verification. No dependency `vendor/` tree is tracked in this fork.

Go build tools use independent checked-in Go module manifests and checksum files. Buildx, Compose, Distribution Registry and Docker CLI v25.0.5 (integration) are compiled from the verified native modules in `tools/`. Docker CLI v29.9.3 (development) has its own canonical `tools/dockercli/go.mod` and `go.sum`, committed byte-for-byte from the upstream release's dependency manifests. The source-only module under `tools/dockercli/source` locks the exact upstream source archive and checksum using Go Modules. The source stage checks the upstream manifest contents against the committed canonical files, removes the upstream nonstandard names, and compiles the source as its own module. No dependency tree, build-time manifest rename, source patch, compiler language override, or alternative acquisition path is used. Manifest integrity is checked after compilation.

From the root module:

```sh
go build ./...
go test ./...
```

The primary CI workflow (`ci.yml`) combines build, module validation, Linux unit/integration, VM and external BuildKit Linux checks, sharing one DCO check and the Linux static binary artifact. The Windows workflow (`windows.yml`) cross-compiles the complete Windows test artifact set once per run and shares it with the native runtime/storage matrix, unit tests, flaky-test suite and external BuildKit Windows suite. Integration test sharding is prepared once. Build outputs are exported into dedicated bundles directories, never into the tracked build configuration directory. Unit tests run once per Windows version because their configuration does not depend on the storage/runtime lane. Windows Server 2022 retains its daily schedule; 2025 runs on pushes and pull requests; a manual Windows run executes both versions. Distinct release, security and repository-metadata triggers are kept independent. Ordinary compilation and tests do not require dependency synchronization scripts or regenerating generated files.

## Target dependency architecture

The coexistence of Go modules, vendor trees, external executable downloads, Git checkouts and native toolchains is the structural problem being addressed. Native Go module manifests are the sole intended acquisition path for compatible Go libraries and build tools. A published binary or OCI image is not, on its own, a justification for bypassing Go Modules.

The Dockerfile prepares a platform-specific system base with the required C/CGO compilers, headers and native libraries before Go module resolution and compilation. These system prerequisites are separate from the Go module graph. Go dependencies and Go tools must be resolved from committed manifests, checksums verified and compiled from source. Non-Go build-time generators are isolated, and non-Go runtime requirements are progressively removed where equivalent Go implementations are viable. No fallback acquisition paths, compatibility adapters or tracked temporary dependency artifacts are permitted.

The following sections describe the current implementation rather than the completed target. The resolver verified the native manifests and Linux/Windows compilation for Buildx v0.39.0, Compose v5.7.1, Distribution Registry v3.1.2 and Docker CLI v25.0.5. Their original prebuilt acquisition paths have been removed. Docker CLI v29.9.3 is now built in an isolated multi-stage build using its own upstream module manifests. This avoids compiling the command as a legacy Go 1.16 dependency. The previous official CLI image and `docker:dind` base have been removed from the main Dockerfile. The new image must still pass end-to-end validation. External compatibility suites are not Moby runtime dependencies.

## Runtime and system build inputs

Containerd, ctr, the Linux runc shim and runc are compiled from the checked-in native tool modules in `tools/containerd` and `tools/runc`. The Windows runhcs shim is built from its independent checked-in `tools/runhcs` module, using the hcsshim version selected by containerd. Reporting tools, Buildx, Compose, Docker CLI v25.0.5, the test registry and buildctl likewise use independent checked-in tool modules. Linux and Windows registry builds use the same v3.1.2 module and release metadata. All Go builds use the public module proxy and checksum database with read-only manifests.

The main Linux build and frozen-image preparation use the same dated, signed Debian Snapshot source as Protobuf generation. The main Dockerfile prepares shared native compiler, libc and seccomp stages, extended only where needed by each native consumer. The engine's native stage adds its remaining linker and system-library prerequisites before Go module resolution. Pure-Go tools continue to use the lightweight base. Engine builds resolve and verify the committed root module in the common Linux-hosted cross-build before compilation for Linux and Windows, using the checked-in local API and client module manifests. The Linux engine shares the native Go module cache across builds; the native C build stages do not use a Go build cache. Non-Go source dependencies (Tini and crun) are built at immutable Git commits verified by the Dockerfile frontend. Their component-specific native package stages (`native-tini`, `native-crun`) are distinct from source compilation. Tini provides the engine's existing init/reaping behavior, and crun preserves independent OCI runtime test coverage. They remain explicit non-Go requirements until equivalent implementations can be demonstrated without changing behavior or removing coverage. The Windows container utility is now maintained in `cmd/containerutility` and compiled from the root module using only Go's standard library and the Windows account-lookup API. It preserves the `containerutility.exe` name, `getaccountsid` command, version interface and native error codes, without the archived C++ checkout or MinGW C++ compiler. Its executable and native tests are included in the existing Windows test workflow. Native execution remains to be verified. The host-native crun and target-specific cross-compilation prerequisites remain separate to preserve platform semantics.

The `integration/dockerinit` contract suite tests the installed `docker-init` artifact, independently of its implementation, as part of the existing Linux integration matrix. It checks informational options, exit status and remapping, signal forwarding (including SIGPROF and SIGURG), process groups, orphan reaping, parent-death notification and foreground terminal ownership. The daemon integration test also exercises PID 1 and signal delivery via `--init`. A local baseline against Tini 0.19.0 passed; a conventional Go `os/signal.Notify` supervisor failed to forward SIGPROF because the Go runtime reserves it for profiling. Do not remove Tini until its observable contract has a verified Go replacement. crun remains an independent OCI runtime in the development/test image; substituting another instance of runc is not equivalent coverage. No replacement is introduced in this validation change. Unused CRIU acquisition, legacy installers and the alternative simple Dockerfile have been removed; the supported development build is the main Dockerfile's `dev` target.

The root Dockerfile and docker-bake.hcl are the single build entry point for Linux and Windows. The windows-test-binaries and windows-buildkit-binaries targets cross-compile the engine, client, containerd, runhcs, reporting tools and compatibility tools from verified module manifests on a Linux BuildKit worker. The Windows workflows download the compiled artifacts and execute unit, integration, integration-cli, flaky and external BuildKit tests on native Windows hosts. Native unit tests use the pinned Go version and the runner's C compiler for CGO; hack/make.ps1 is exclusively a test and validation driver. The independent Windows development Dockerfile and its toolchain/runtime provisioners have been removed. The Windows BusyBox test image is the first named stage of the same root Dockerfile and is built by the native Windows engine under test. The classic builder dispatches only through the selected first stage; the Linux BuildKit builds do not depend on that Windows stage.

Exactly one Dockerfile is tracked at the repository root. Generation, API validation, vulnerability analysis, Windows resource generation, native test fixtures and network diagnostic images are isolated named stages of it. Parser test inputs remain byte-identical .txt files under integration/build/testdata, not separate project build definitions. The consolidated CI workflow enforces the single-file invariant in its module-validation job. Platform-specific assembly copies only the binaries supported by that OS, with no dummy binary stages. The OpenAPI image pins the complete Python package version set observed in the validated API workflow, verifies distribution hashes with pip, and pins its Alpine packages. Redoc and the Linux OpenTelemetry collector use immutable OCI digests.

## Native Docker-in-Docker image

The `dind` target assembles the locally built engine, containerd, runc, init, rootlesskit, CLI and plugins on a pinned Debian slim base. The runtime stage installs system libraries and utilities through the signed Snapshot repository. The Go compiler, native build toolchains and module caches remain in the build stages. The existing `hack/dind` wrapper configures nested mounts and cgroups; the native Go entrypoint prepares TLS certificates with the standard library and executes the daemon under the existing docker-init.

The default privileged, rootful daemon listens on the Unix socket and TLS port 2376, using `DOCKER_TLS_CERTDIR=/certs`. For remote clients, mount the client certificates and explicitly configure the Docker host and TLS client settings. Set an empty `DOCKER_TLS_CERTDIR` only when intentionally requesting the insecure port 2375 in an isolated test environment. Explicit commands are executed as given; use `docker <command>` for client commands and explicit daemon flags when invoking `dockerd` directly. Rootless startup remains an explicit command. The new entrypoint does not infer a remote endpoint or switch iptables implementations automatically. Existing externally provisioned server credentials are verified rather than overwritten.

The image build checks the engine and client/plugin versions. Unit tests cover certificate issuance, existing CA reuse, externally provisioned credentials and invalid SANs. Runtime compatibility with the kernel and nested containers still requires functional validation.

## Network diagnostic utilities

The network diagnostic client, network database test tool and SSD are compiled from the shared verified root Go module in independent build stages, so a change in one diagnostic tool does not prevent building the others. SSD replaces the Python 2 implementation using the existing Go client, IPVS and netlink dependencies. It reads IPVS state directly, validates published-port rules for the iptables backend, and discovers the registry digest of its own running container image for cluster-wide gossip checks. It resolves the configured repository against the actual image ID, rejects unpublished or ambiguous image references before service creation, and requires no separate image override. The network-support image executes the checked-in support script directly, without fetching a mutable script or falling back to an older copy. These auxiliary targets require functional validation against a real networking environment.

## External dependencies and compatibility tests

The native Go manifests are the dependency source for code and Go tools built by Moby. Inputs outside Go's module system (OS packages, the official Protobuf compiler, toolchains and external release binaries) are handled by the existing platform-specific build stages or provisioning scripts. There is no separate fixture factory, dependency registry or alternative module manager.

BuildKit's Linux integration image and harness are external compatibility tests, not dependencies of the Moby runtime build. The source checkout is locked to the full upstream commit in `build/buildkit-test.lock`; the Moby workflow does not modify it or copy its vendor tree into this repository. The upstream image uses its own vendor-mode compilation and has mutable internal inputs, including gocovmerge at latest. Those are upstream test-environment implementation details, not a second acquisition path for Moby Go dependencies. Moby's own test invocation requests read-only Go dependency resolution. Windows artifact builds consume the standalone native tool modules without a redundant BuildKit checkout; Windows tests use the locked external suite.

The VM workflow exercises real operating-system compatibility. AlmaLinux 8.10 uses a dated image and SHA-256 digest without a latest-image fallback. Tumbleweed remains a rolling distribution to retain recent-kernel and SELinux coverage. Its native signed package repository is used for OS packages; the guest image is not persistently cached across runs. AlmaLinux uses the explicitly enabled signed repositories. These OS packages are not Go dependencies. Kernel and RPM versions are recorded in the job log, without requiring a separately published snapshot or VM image. Go builds inside both guests use the same read-only module policy as the development image.

## SwarmKit integration

The root `go.mod` declares `github.com/moby/swarmkit/v2` as a dependency and uses a single module replacement:

```go
replace github.com/moby/swarmkit/v2 => github.com/orqesta/swarmkit/v2 v2.0.0-20261112170507-cf6d063b76df
```

This preserves Moby's existing SwarmKit import path while selecting a specific, immutable source revision from the Orqesta fork. It does not yet select the latest SwarmKit fork revision. Moby also still depends directly on `github.com/docker/go-events` for its own consumers; SwarmKit's migration of its internal event transport does not eliminate those Moby usages.

## Protocol Buffers

The Protobuf schemas are contracts. Generated `.pb.go` files are checked into the repository and ordinary builds consume them without invoking generators.

The official `protoc` compiler is provisioned in the isolated generation target of the root Dockerfile from a dated, signed Debian Snapshot archive. Go generators are built from the root module and its committed checksums. `make generate-files` exports only the distributed generated sources and seccomp profile and removes its temporary export directory on exit. Generation output must pass validation before this change is accepted.

## Validation boundary

A successful build or CI run demonstrates the corresponding compile and test scope. It does not establish that an Orqesta-built Docker Engine has passed end-to-end single-node or multi-node deployment tests. The newer SwarmKit event-transport changes must be integrated and validated separately.
