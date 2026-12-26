# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

ARG GO_VERSION=1.27.4

# External executables and cross-compilation helpers are fixed below.

ARG SYSTEMD="false"
ARG FIREWALLD="false"
ARG DOCKER_STATIC=1
ARG WINDOWS_BASE_IMAGE=mcr.microsoft.com/windows/servercore
ARG WINDOWS_BASE_IMAGE_TAG=ltsc2022@sha256:f1a914079973258061ddbc95a9af579eab2ee252a6fddb254b1be5d769761acd
ARG BUSYBOX_VERSION=FRP-5007-g82accfc19
ARG BUSYBOX_SHA256SUM=8263abc2aee6b6f3b3c41aa704bee98987bf7b1ea9bce833f75c7bce89ec1602

# delve is currently only supported on linux/amd64, linux/arm64, and linux/ppc64le;
# https://github.com/go-delve/delve/blob/v1.26.0/pkg/proc/native/support_sentinel.go#L1
# https://github.com/go-delve/delve/blob/v1.26.0/pkg/proc/native/support_sentinel_linux.go#L1
#
# Remove supported, non-experimental platforms; if anything remains, it's unsupported.
ARG DELVE_SUPPORTED=${TARGETPLATFORM#linux/amd64}
ARG DELVE_SUPPORTED=${DELVE_SUPPORTED#linux/arm64}
ARG DELVE_SUPPORTED=${DELVE_SUPPORTED#linux/ppc64le}
ARG DELVE_SUPPORTED=${DELVE_SUPPORTED#linux/riscv64}
ARG DELVE_SUPPORTED=${DELVE_SUPPORTED:+"unsupported"}
ARG DELVE_SUPPORTED=${DELVE_SUPPORTED:-"supported"}

# This native Windows test-fixture target must be first: the Windows legacy
# builder dispatches stages up to the selected target. Linux BuildKit builds
# only the reachable Linux-hosted stages below.
FROM ${WINDOWS_BASE_IMAGE}:${WINDOWS_BASE_IMAGE_TAG} AS windows-busybox
ARG BUSYBOX_VERSION
ARG BUSYBOX_SHA256SUM
SHELL ["powershell", "-NoProfile", "-Command", "$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue';"]
RUN New-Item -ItemType Directory -Force C:/bin | Out-Null
ADD https://github.com/moby/busybox/releases/download/${BUSYBOX_VERSION}/busybox-w64-${BUSYBOX_VERSION}.exe /bin/busybox.exe
RUN if ((Get-FileHash -Path C:/bin/busybox.exe -Algorithm SHA256).Hash -ne $env:BUSYBOX_SHA256SUM) { throw 'BusyBox checksum mismatch' }
RUN $applets = & C:/bin/busybox.exe --list; if ($LASTEXITCODE -ne 0) { throw 'BusyBox applet enumeration failed' }; foreach ($applet in $applets) { if ($applet -ne 'busybox') { & cmd /c mklink ('C:\bin\' + $applet + '.exe') 'C:\bin\busybox.exe'; if ($LASTEXITCODE -ne 0) { throw "BusyBox applet link failed: $applet" } } }
RUN [Environment]::SetEnvironmentVariable('Path', ('C:\bin;' + [Environment]::GetEnvironmentVariable('Path', 'Machine')), 'Machine')
CMD ["sh"]

# cross compilation helper
FROM --platform=$BUILDPLATFORM tonistiigi/xx:1.10.0@sha256:40fe21f44bb8cddf1eb1226db190d0a984118f62ee02a91b77d99448d28264a6 AS xx

# base
FROM --platform=$BUILDPLATFORM golang:1.27.4-trixie@sha256:0265811751813d84b20ece57dc7af6c2f9832595c5e8dc3d138f05aca9f9bf28 AS base
COPY --from=xx / /
# Disable collecting local telemetry, as collected by Go and Delve;
#
# - https://github.com/go-delve/delve/blob/v1.24.1/CHANGELOG.md#1231-2024-09-23
# - https://go.dev/doc/telemetry#background
RUN go telemetry off && [ "$(go telemetry)" = "off" ] || { echo "Failed to disable Go telemetry"; exit 1; }
RUN echo 'Binary::apt::APT::Keep-Downloaded-Packages "true";' > /etc/apt/apt.conf.d/keep-cache
RUN rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
COPY build/debian-trixie.sources /etc/apt/sources.list.d/debian.sources
COPY build/debian-apt.conf /etc/apt/apt.conf.d/99-moby-strict-update
RUN apt-get update && apt-get install --no-install-recommends -y file
ENV GOWORK=off GOFLAGS=-mod=readonly GOTOOLCHAIN=local \
    GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    GOPRIVATE="" GONOPROXY=none GONOSUMDB=none GOINSECURE=""


# Prepare native build prerequisites independently of Go module resolution.
# These stages are shared only by consumers that actually need the packages.
FROM base AS native-compiler
ARG TARGETPLATFORM
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && xx-apt-get install -y --no-install-recommends \
            gcc \
            pkg-config

FROM native-compiler AS native-libc
ARG TARGETPLATFORM
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && xx-apt-get install -y --no-install-recommends \
            libc6-dev \
            linux-libc-dev

FROM native-libc AS native-seccomp
ARG TARGETPLATFORM
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && xx-apt-get install -y --no-install-recommends \
            libseccomp-dev

# registry
FROM base AS registry
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/registry,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=registry-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -ldflags '-s -w -X github.com/distribution/distribution/v3/version.version=3.1.2 -X github.com/distribution/distribution/v3/version.revision=3220848f15d9279c66a41aa0a257469e6aede1e9 -X github.com/distribution/distribution/v3/version.mainpkg=github.com/distribution/distribution/v3' -o /build/registry github.com/distribution/distribution/v3/cmd/registry
  xx-verify --static /build/registry
EOT

# frozen-images
# See also frozenImages in "testutil/environment/protect.go" (which needs to
# be updated when adding images to this list)
FROM debian:trixie@sha256:3cda3ca472ce45507a5109c6a3907093e24d9ae67d55954c9a07a45665dafba2 AS frozen-images
# Bootstrap HTTPS trust from the pinned toolchain image before using Snapshot.
COPY --from=base /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
RUN rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
COPY build/debian-trixie.sources /etc/apt/sources.list.d/debian.sources
COPY build/debian-apt.conf /etc/apt/apt.conf.d/99-moby-strict-update
RUN --mount=type=cache,sharing=locked,id=moby-frozen-images-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-frozen-images-aptcache,target=/var/cache/apt \
       apt-get update && apt-get install -y --no-install-recommends \
           ca-certificates \
           curl \
           jq
# Get useful and necessary Hub images so we can "docker load" locally instead of pulling
COPY contrib/download-frozen-image-v2.sh /
ARG TARGETARCH
ARG TARGETVARIANT
RUN /download-frozen-image-v2.sh /build \
        busybox:latest@sha256:95cf004f559831017cdf4628aaf1bb30133677be8702a8c5f2994629f637a209 \
        busybox:glibc@sha256:1f81263701cddf6402afe9f33fca0266d9fff379e59b1748f33d3072da71ee85 \
        debian:trixie-slim@sha256:c85a2732e97694ea77237c61304b3bb410e0e961dd6ee945997a06c788c545bb \
        hello-world:latest@sha256:d58e752213a51785838f9eed2b7a498ffa1cb3aa7f946dda11af39286c3db9a9 \
        arm32v7/hello-world:latest@sha256:50b8560ad574c779908da71f7ce370c0a2471c098d44d1c8f6b513c5a55eeeb1 \
        hello-world:amd64@sha256:90659bf80b44ce6be8234e6ff90a1ac34acbeb826903b02cfa0da11c82cbc042 \
        hello-world:arm64@sha256:963612c5503f3f1674f315c67089dee577d8cc6afc18565e0b4183ae355fb343

# delve
FROM base AS delve-supported
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/delve,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -o /build/dlv github.com/go-delve/delve/cmd/dlv
  xx-verify /build/dlv
EOT

FROM base AS gowinres
WORKDIR /usr/src/moby-tool
RUN --mount=type=bind,source=tools/winres,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/go-winres github.com/tc-hib/go-winres
EOT

# containerd and its Linux shim are Go commands with their own locked module.
FROM native-compiler AS containerd-build
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
ARG DOCKER_STATIC
RUN --mount=type=bind,source=tools/containerd,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=containerd-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  tags="grpcnotrace urfave_cli_no_docs"
  ldflags="-X github.com/containerd/containerd/v2/version.Version=v2.4.2 -X github.com/containerd/containerd/v2/version.Revision=b7a25261e029d68978bbf290df0a62fc819b3c51 -X github.com/containerd/containerd/v2/version.Package=github.com/containerd/containerd/v2 -s -w"
  verify_flags=
  cgo_enabled=1
  if [ "$DOCKER_STATIC" = "1" ]; then
      tags="$tags osusergo netgo static_build"
      ldflags="$ldflags -extldflags -static"
      verify_flags=--static
      cgo_enabled=0
  fi
  exe_suffix=
  if [ "$(xx-info os)" = "windows" ]; then
      exe_suffix=.exe
  fi
  mkdir /build
  for command in containerd ctr; do
      CGO_ENABLED=$cgo_enabled xx-go build -mod=readonly -trimpath -tags "$tags" -ldflags "$ldflags" -o "/build/$command$exe_suffix" "github.com/containerd/containerd/v2/cmd/$command"
      xx-verify $verify_flags "/build/$command$exe_suffix"
  done
  if [ "$(xx-info os)" != "windows" ]; then
      CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -tags "$tags no_grpc" -ldflags "$ldflags" -o /build/containerd-shim-runc-v2 github.com/containerd/containerd/v2/cmd/containerd-shim-runc-v2
      xx-verify --static /build/containerd-shim-runc-v2
  fi
EOT

# Build the Windows shim using its own committed native tool module.
FROM base AS runhcs-build
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/runhcs,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=runhcs-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/containerd-shim-runhcs-v1.exe github.com/Microsoft/hcsshim/cmd/containerd-shim-runhcs-v1
  xx-verify --static /build/containerd-shim-runhcs-v1.exe
EOT

FROM containerd-build AS containerd-linux
FROM containerd-build AS containerd-windows
COPY --from=runhcs-build /build/ /build/
FROM containerd-${TARGETOS} AS containerd

FROM base AS golangci_lint
WORKDIR /usr/src/moby-tool
RUN --mount=type=bind,source=tools/lint,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/golangci-lint github.com/golangci/golangci-lint/v2/cmd/golangci-lint
EOT
FROM base AS gotestsum
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/gotestsum,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/root/.cache/go-build,id=gotestsum-build-$TARGETPLATFORM \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/gotestsum gotest.tools/gotestsum
  xx-verify --static /build/gotestsum
EOT
# CI reporting and test discovery use the same verified module builds.
FROM base AS teststat
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/teststat,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/root/.cache/go-build,id=teststat-build-$TARGETPLATFORM \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/teststat github.com/vearutop/teststat
  xx-verify --static /build/teststat
EOT

FROM base AS gotestlist
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/gotestlist,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/root/.cache/go-build,id=gotestlist-build-$TARGETPLATFORM \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/gotestlist github.com/crazy-max/gotestlist/cmd/gotestlist
  xx-verify --static /build/gotestlist
EOT

FROM scratch AS ci-tools
COPY --from=teststat /build/teststat /teststat
COPY --from=gotestlist /build/gotestlist /gotestlist

FROM base AS shfmt
WORKDIR /usr/src/moby-tool
RUN --mount=type=bind,source=tools/shfmt,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/shfmt mvdan.cc/sh/v3/cmd/shfmt
EOT
FROM base AS gopls
WORKDIR /usr/src/moby-tool
RUN --mount=type=bind,source=tools/gopls,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/gopls golang.org/x/tools/gopls
EOT

# Resolve the exact CLI source using a source-only native Go module.
# The build manifests have their standard names in the repository. They are
# identical to the release's nonstandard vendor.mod and vendor.sum files.
FROM base AS dockercli-source
WORKDIR /usr/src/moby-tool
RUN --mount=type=bind,source=tools/dockercli/source,target=/usr/src/moby-tool,ro \
    --mount=type=bind,source=tools/dockercli,target=/usr/src/dockercli-manifests,ro \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  test "$(go list -m -f '{{.Version}}' github.com/docker/cli)" = v29.9.3+incompatible
  go mod download
  go mod verify
  cp -a "$(go list -m -f '{{.Dir}}' github.com/docker/cli)" /usr/src/dockercli
  chmod u+w /usr/src/dockercli
  cd /usr/src/dockercli
  test ! -d vendor
  test ! -e go.mod
  test ! -e go.sum
  cmp vendor.mod /usr/src/dockercli-manifests/go.mod
  cmp vendor.sum /usr/src/dockercli-manifests/go.sum
  rm vendor.mod vendor.sum
EOT

FROM base AS dockercli
WORKDIR /usr/src/dockercli
COPY --from=dockercli-source /usr/src/dockercli/ ./
ARG TARGETPLATFORM
ARG BUILDPLATFORM
RUN --mount=type=bind,source=tools/dockercli/go.mod,target=/usr/src/dockercli/go.mod,ro \
    --mount=type=bind,source=tools/dockercli/go.sum,target=/usr/src/dockercli/go.sum,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=dockercli-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  ldflags='-s -w -X github.com/docker/cli/cli/version.Version=29.9.3 -X github.com/docker/cli/cli/version.GitCommit=5457199aa57c45e990c59c89cab5f02b817238d7'
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -tags grpcnotrace -ldflags "$ldflags" -o /build/docker ./cmd/docker
  xx-verify --static /build/docker
  if [ "$TARGETPLATFORM" = "$BUILDPLATFORM" ]; then
      /build/docker --version
      /build/docker completion bash > /completion.bash
  else
      CGO_ENABLED=0 go build -mod=readonly -trimpath -tags grpcnotrace -ldflags "$ldflags" -o /tmp/docker-host ./cmd/docker
      /tmp/docker-host completion bash > /completion.bash
      rm /tmp/docker-host
  fi
EOT

FROM base AS dockercli-integration
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/dockercli-integration,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=dockercli-integration-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -ldflags '-s -w -X github.com/docker/cli/cli/version.Version=25.0.5 -X github.com/docker/cli/cli/version.GitCommit=5dc9bcc5b78ed23f12cdd68e4285ea1c216ce2a1' -o /build/docker github.com/docker/cli/cmd/docker
  xx-verify --static /build/docker
EOT

# runc uses the verified command module, with the upstream Linux build tags.
FROM native-seccomp AS runc-build
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
ARG DOCKER_STATIC
RUN --mount=type=bind,source=tools/runc,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=runc-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  tags="seccomp urfave_cli_no_docs"
  ldflags="-X main.gitCommit=v1.5.3-0-g46365c629"
  buildmode=
  verify_flags=
  arch=$(xx-go env GOARCH)
  if [ "$DOCKER_STATIC" = "1" ]; then
      tags="$tags netgo osusergo"
      verify_flags=--static
      case "$arch" in
          amd64|arm64)
              buildmode=-buildmode=pie
              ldflags="$ldflags -linkmode external -extldflags -static-pie"
              ;;
          *)
              ldflags="$ldflags -extldflags -static"
              ;;
      esac
  else
      case "$arch" in
          386|amd64|arm|arm64|loong64|ppc64le|riscv64|s390x) buildmode=-buildmode=pie ;;
      esac
  fi
  CGO_ENABLED=1 xx-go build -mod=readonly -trimpath $buildmode -tags "$tags" -ldflags "$ldflags" -o /build/runc github.com/opencontainers/runc
  xx-verify $verify_flags /build/runc
EOT

# Tini is a native system prerequisite. Obtain the static executable for
# the requested architecture from the signed Debian snapshot, without
# installing or executing foreign-architecture packages on the build host.
FROM base AS native-init
ARG TARGETPLATFORM
WORKDIR /tmp/tini-package
RUN <<EOT
  set -ex
  test "$(xx-info os)" = linux
  arch=$(xx-info debian-arch)
  version=0.19.0-3+b8
  if [ "$arch" != "$(dpkg --print-architecture)" ]; then
      dpkg --add-architecture "$arch"
  fi
  apt-get update
  apt-get download "tini:$arch=$version"
  set -- tini_*.deb
  test "$#" -eq 1
  test -f "$1"
  test "$(dpkg-deb -f "$1" Package)" = tini
  test "$(dpkg-deb -f "$1" Architecture)" = "$arch"
  test "$(dpkg-deb -f "$1" Version)" = "$version"
  dpkg-deb -x "$1" extracted
  install -D -m 0755 extracted/usr/bin/tini-static /build/docker-init
  xx-verify --static /build/docker-init
  rm -rf extracted "$1" /var/lib/apt/lists/*
EOT

# rootlesskit
FROM native-libc AS rootlesskit-build
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
ARG DOCKER_STATIC
RUN --mount=type=bind,source=tools/rootlesskit,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=rootlesskit-build-$TARGETPLATFORM <<EOT
  set -e

  go mod download
  go mod verify
  if [ "$DOCKER_STATIC" = "1" ]; then
      set -x
      export CGO_ENABLED=0
      xx-go build -tags=urfave_cli_no_docs -ldflags='-s -w' -o /build/rootlesskit github.com/rootless-containers/rootlesskit/v3/cmd/rootlesskit
      xx-verify --static /build/rootlesskit
  else
      set -x
      export CGO_ENABLED=1
      xx-go build -ldflags='-s -w -linkmode=external' -o /build/rootlesskit github.com/rootless-containers/rootlesskit/v3/cmd/rootlesskit
      xx-verify /build/rootlesskit
  fi
EOT
COPY --link ./contrib/dockerd-rootless.sh /build/
COPY --link ./contrib/dockerd-rootless-setuptool.sh /build/

# Windows account SID utility: standard-library Windows API calls, no CGO.
FROM base AS containerutility-build
WORKDIR /usr/src/moby
COPY go.mod go.sum ./
COPY api/go.mod api/go.sum ./api/
COPY client/go.mod client/go.sum ./client/
COPY cmd/containerutility/ ./cmd/containerutility/
ARG TARGETPLATFORM
RUN --mount=type=cache,target=/root/.cache/go-build,id=containerutility-build-$TARGETPLATFORM <<EOT
  set -ex
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/containerutility.exe ./cmd/containerutility
  xx-verify --static /build/containerutility.exe
EOT

FROM base AS buildx
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/buildx,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=buildx-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -ldflags '-s -w -X github.com/docker/buildx/version.Version=v0.39.0 -X github.com/docker/buildx/version.Revision=360040a78d6113dc84e5d4dcdf0f438e1be7a41f -X github.com/docker/buildx/version.Package=github.com/docker/buildx' -o /buildx github.com/docker/buildx/cmd/buildx
  xx-verify --static /buildx
EOT

FROM base AS compose
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/compose,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=compose-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -tags e2e -ldflags '-w -X github.com/docker/compose/v5/internal.Version=v5.7.1' -o /docker-compose github.com/docker/compose/v5/cmd
  xx-verify --static /docker-compose
EOT

FROM base AS dev-tools
# Install the native OCI compatibility runtime and its shared libraries using
# the same signed Debian snapshot as the other system dependencies.
# This version is for functional testing only; security updates are required
# before merging or distributing the development image.
RUN --mount=type=cache,sharing=locked,id=moby-dev-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-dev-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install -y --no-install-recommends crun=1.21-1 \
        && test "$(dpkg-query -W -f='${Version}' crun)" = '1.21-1' \
        && /usr/bin/crun --version
COPY --link --from=frozen-images /build/ /docker-frozen-images
COPY --link --from=gowinres      /build/ /usr/local/bin/
COPY --link --from=native-init          /build/ /usr/local/bin/
COPY --link --from=registry      /build/ /usr/local/bin/

COPY --link --from=gotestsum     /build/ /usr/local/bin/
COPY --link --from=golangci_lint /build/ /usr/local/bin/
COPY --link --from=shfmt         /build/ /usr/local/bin/
COPY --link --from=runc-build          /build/ /usr/local/bin/
COPY --link --from=containerd    /build/ /usr/local/bin/
COPY --link --from=rootlesskit-build   /build/ /usr/local/bin/
COPY --link build/config/daemon.json /etc/docker/daemon.json
COPY --link --from=buildx        /buildx /usr/local/libexec/docker/cli-plugins/docker-buildx
COPY --link --from=compose       /docker-compose /usr/libexec/docker/cli-plugins/docker-compose

ENV PATH=/usr/local/cli:$PATH
ENV TEST_CLIENT_BINARY=/usr/local/cli-integration/docker
ENV CONTAINERD_ADDRESS=/run/docker/containerd/containerd.sock
ENV CONTAINERD_NAMESPACE=moby
WORKDIR /usr/src/moby
VOLUME /var/lib/docker
VOLUME /home/unprivilegeduser/.local/share/docker
# Wrap all commands in the "docker-in-docker" script to allow nested containers
ENTRYPOINT ["hack/dind"]

# Delve is deliberately absent on architectures it does not support.
FROM dev-tools AS dev-delve-supported
COPY --link --from=delve-supported /build/ /usr/local/bin/

FROM dev-tools AS dev-delve-unsupported
FROM dev-delve-${DELVE_SUPPORTED} AS dev-systemd-false

FROM dev-systemd-false AS dev-systemd-true
RUN --mount=type=cache,sharing=locked,id=moby-dev-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-dev-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install -y --no-install-recommends \
            dbus \
            dbus-user-session \
            systemd \
            systemd-sysv
# Delegate cgroup controllers for rootless integration with systemd.
COPY --link build/config/systemd/user@.service.d/delegate.conf /etc/systemd/system/user@.service.d/delegate.conf
ENTRYPOINT ["hack/dind-systemd"]

FROM dev-systemd-${SYSTEMD} AS dev-firewalld-false

FROM dev-systemd-true AS dev-firewalld-true
RUN --mount=type=cache,sharing=locked,id=moby-dev-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-dev-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install -y --no-install-recommends \
            firewalld
# Static configuration is provisioned at build time and activated only
# when the existing runtime FIREWALLD setting requests it.
COPY --link build/config/firewalld/ /usr/share/moby/firewalld/

FROM dev-firewalld-${FIREWALLD} AS dev-base
RUN groupadd -r docker
RUN useradd --create-home --gid docker unprivilegeduser \
 && mkdir -p /home/unprivilegeduser/.local/share/docker \
 && chown -R unprivilegeduser /home/unprivilegeduser
# Let us use a .bashrc file
RUN ln -sfv /usr/src/moby/.bashrc ~/.bashrc
# Activate bash completion
RUN echo "source /usr/share/bash-completion/bash_completion" >> /etc/bash.bashrc
RUN ldconfig
# Set dev environment as safe git directory to prevent "dubious ownership" errors
# when bind-mounting the source into the dev-container. See https://github.com/moby/moby/pull/44930
RUN git config --global --add safe.directory /usr/src/moby
# This should only install packages that are specifically needed for the dev environment and nothing else
# Do you really need to add another package here? Can it be done in a different build stage?
RUN --mount=type=cache,sharing=locked,id=moby-dev-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-dev-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install -y --no-install-recommends \
            apparmor \
            bash-completion \
            bzip2 \
            e2fsprogs \
            fuse-overlayfs \
            inetutils-ping \
            iproute2 \
            iptables \
            nftables \
            jq \
            libcap2-bin \
            libnet1 \
            libnftables-dev \
            libnl-3-200 \
            libprotobuf-c1 \
            nano \
            net-tools \
            netcat-openbsd \
            patch \
            pigz \
            sudo \
            systemd-journal-remote \
            thin-provisioning-tools \
            uidmap \
            vim \
            vim-common \
            xfsprogs \
            xz-utils \
            zip \
            zstd \
            gcc \
            pkg-config \
            libseccomp-dev \
            libsystemd-dev \
            yamllint
COPY --link --from=dockercli             /build/ /usr/local/cli
COPY --link --from=dockercli             /completion.bash /etc/bash_completion.d/docker
COPY --link --from=dockercli-integration /build/ /usr/local/cli-integration

# Complete the engine's native environment before resolving Go modules.
FROM native-seccomp AS native-engine-linux
ARG TARGETPLATFORM
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && xx-apt-get install --no-install-recommends -y \
            libnftables-dev \
            libsystemd-dev

# Windows uses the cross compiler, not Linux-only kernel headers and libraries.
FROM native-compiler AS native-engine-windows
ARG TARGETPLATFORM
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && xx-apt-get install -y --no-install-recommends libc6-dev

FROM native-engine-${TARGETOS} AS native-engine
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install --no-install-recommends -y \
            clang \
            lld \
            llvm \
            icoutils

FROM native-engine AS build
COPY --from=gowinres /build/ /usr/local/bin/
WORKDIR /usr/src/moby
ENV CGO_ENABLED=1
ARG TARGETPLATFORM
ARG DOCKER_BUILDTAGS
ARG DOCKER_DEBUG
ARG DOCKER_GITCOMMIT=HEAD
ARG DOCKER_LDFLAGS
ARG DOCKER_STATIC
ARG VERSION
ARG PLATFORM
ARG PRODUCT
ARG DEFAULT_PRODUCT_LICENSE
ARG PACKAGER_NAME
# PREFIX overrides DEST dir in make.sh script otherwise it fails because of
# read only mount in current work dir
ENV PREFIX=/tmp
RUN <<EOT
  set -ex
  # in bullseye arm64 target does not link with lld so configure it to use ld instead
  if [ "$(xx-info arch)" = "arm64" ]; then
    XX_CC_PREFER_LINKER=ld xx-clang --setup-target-triple
  fi
EOT
RUN --mount=type=bind,target=.,rw \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=moby-build-$TARGETPLATFORM <<EOT
  set -e

  go mod download
  go mod verify

  target=dynbinary
  verify_flags=
  exe_suffix=
  if [ "$DOCKER_STATIC" = "1" ]; then
      target=binary
      verify_flags=--static
  fi
  if [ "$(xx-info os)" = "windows" ]; then
      exe_suffix=.exe
  fi

  set -x
  xx-go --wrap
  PKG_CONFIG=$(xx-go env PKG_CONFIG) ./hack/make.sh "$target"
  xx-verify $verify_flags "/tmp/bundles/${target}-daemon/dockerd${exe_suffix}"
  if [ "$(xx-info os)" = "linux" ]; then
      xx-verify $verify_flags "/tmp/bundles/${target}-daemon/docker-proxy"
  fi
  mkdir /build
  mv /tmp/bundles/${target}-daemon/* /build/
EOT

# usage:
# > docker buildx bake binary
# > DOCKER_STATIC=0 docker buildx bake binary
# or
# > make binary
# > make dynbinary
FROM scratch AS binary
COPY --from=build /build/ /

# usage:
# > docker buildx bake all
FROM scratch AS all-linux
COPY --link --from=native-init        /build/ /
COPY --link --from=runc-build        /build/ /
COPY --link --from=containerd-linux  /build/ /
COPY --link --from=rootlesskit-build /build/ /
COPY --link --from=build             /build/ /

FROM scratch AS all-windows
COPY --link --from=containerd-windows /build/ /
COPY --link --from=containerutility-build /build/ /
COPY --link --from=build              /build/ /

FROM all-${TARGETOS} AS all


# Export Windows binaries using the same Linux-hosted cross-compiler as binary-cross.
FROM scratch AS windows-test-binaries
COPY --from=containerutility-build /build/containerutility.exe /containerutility.exe
COPY --from=build /build/dockerd.exe /dockerd.exe
COPY --from=containerd /build/containerd.exe /containerd.exe
COPY --from=containerd /build/ctr.exe /ctr.exe
COPY --from=containerd /build/containerd-shim-runhcs-v1.exe /containerd-shim-runhcs-v1.exe
COPY --from=dockercli-integration /build/docker /docker.exe
COPY --from=buildx /buildx /docker-buildx.exe
COPY --from=gotestsum /build/gotestsum /gotestsum.exe

FROM base AS buildctl
WORKDIR /usr/src/moby-tool
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/buildctl,target=/usr/src/moby-tool,ro \
    --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=buildctl-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/buildctl github.com/moby/buildkit/cmd/buildctl
  xx-verify --static /build/buildctl
EOT

FROM windows-test-binaries AS windows-buildkit-binaries
COPY --from=registry /build/registry /registry.exe
COPY --from=buildctl /build/buildctl /buildctl.exe

# Tools and fixtures for running integration tests directly on a Linux host.
# Build this for the host architecture; the Go toolchain and gotestsum run there.
# The daemon and tests are compiled on the host by hack/make.sh.
FROM scratch AS test-integration-deps
COPY --link --from=base          /usr/local/go/ /usr/local/go/
COPY --link --from=native-init          /build/ /usr/local/bin/
COPY --link --from=runc-build          /build/ /usr/local/bin/
COPY --link --from=containerd    /build/ /usr/local/bin/
COPY --link --from=rootlesskit-build   /build/ /usr/local/bin/
COPY --link --from=dockercli     /build/ /usr/local/bin/
COPY --link --from=gotestsum     /build/ /usr/local/bin/
COPY --link --from=registry      /build/ /usr/local/bin/
COPY --link --from=frozen-images /build/ /docker-frozen-images/

# smoke tests
# usage:
# > docker buildx bake binary-smoketest
FROM base AS smoketest
WORKDIR /usr/local/bin
COPY --from=build /build .
RUN <<EOT
  set -ex
  file dockerd
  dockerd --version
  file docker-proxy
  docker-proxy --version
EOT

# devcontainer is a stage used by .devcontainer/devcontainer.json
FROM dev-base AS devcontainer
COPY --link . .
COPY --link --from=gopls         /build/ /usr/local/bin/

# Build the native entrypoint using only Go's standard library.
FROM base AS dind-entrypoint
WORKDIR /usr/src/moby
ARG TARGETPLATFORM
RUN --mount=type=bind,target=.,ro \
    --mount=type=cache,target=/root/.cache/go-build,id=dind-entrypoint-$TARGETPLATFORM <<EOT
  set -ex
  CGO_ENABLED=0 go test -mod=readonly ./cmd/dind-entrypoint
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -ldflags '-s -w' -o /build/dind-entrypoint ./cmd/dind-entrypoint
  xx-verify --static /build/dind-entrypoint
EOT

# Runtime only: use a signed Debian system base and the binaries built above.
# > docker buildx bake dind
# > docker run -d --privileged --name devdind -p 12376:2376 docker-dind --debug
FROM debian:trixie-slim@sha256:c85a2732e97694ea77237c61304b3bb410e0e961dd6ee945997a06c788c545bb AS dind-runtime
COPY --from=base /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
RUN rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
COPY build/debian-trixie.sources /etc/apt/sources.list.d/debian.sources
COPY build/debian-apt.conf /etc/apt/apt.conf.d/99-moby-strict-update
RUN apt-get update && apt-get install -y --no-install-recommends \
        apparmor \
        ca-certificates \
        e2fsprogs \
        fuse-overlayfs \
        git \
        iproute2 \
        iptables \
        kmod \
        libnftables1 \
        libseccomp2 \
        libsystemd0 \
        mount \
        nftables \
        openssh-client \
        passwd \
        pigz \
        procps \
        slirp4netns \
        uidmap \
        util-linux \
        xfsprogs \
        xz-utils \
    && rm -rf /var/lib/apt/lists/*
RUN groupadd --gid 2375 docker \
    && groupadd --system dockremap \
    && useradd --system --no-create-home --shell /usr/sbin/nologin --gid dockremap dockremap \
    && printf 'dockremap:165536:65536\n' >> /etc/subuid \
    && printf 'dockremap:165536:65536\n' >> /etc/subgid \
    && mkdir -p /certs/client
ENV DOCKER_TLS_CERTDIR=/certs

FROM dind-runtime AS dind
COPY --link --from=all / /usr/local/bin/
COPY --link --from=dockercli /build/docker /usr/local/bin/docker
COPY --link --from=buildx /buildx /usr/local/libexec/docker/cli-plugins/docker-buildx
COPY --link --from=compose /docker-compose /usr/local/libexec/docker/cli-plugins/docker-compose
COPY --link --from=dind-entrypoint /build/dind-entrypoint /usr/local/bin/dind-entrypoint
COPY --chmod=0755 hack/dind /usr/local/bin/dind
RUN docker --version && dockerd --version && docker buildx version && docker compose version
VOLUME /var/lib/docker
EXPOSE 2375 2376
ENTRYPOINT ["/usr/local/bin/dind-entrypoint"]
CMD []


# Protocol buffer and generated source maintenance; only this target needs protoc.
FROM base AS generation-native
RUN apt-get update && apt-get install -y --no-install-recommends \
    protobuf-compiler=3.21.12-11+deb13u1 \
    libprotobuf-dev=3.21.12-11+deb13u1 \
    libprotobuf32t64=3.21.12-11+deb13u1 \
    libprotobuf-lite32t64=3.21.12-11+deb13u1 \
    libprotoc32t64=3.21.12-11+deb13u1 \
    zlib1g-dev=1:1.3.dfsg+really1.3.1-1+deb13u1 \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /usr/src/moby

FROM generation-native AS generation-source
WORKDIR /out
COPY . .
RUN <<EOT
  set -ex
  git config --global user.email "moby@example.com"
  git config --global user.name "moby"
  git init .
  git add .
  git commit -m 'init'
EOT

# Keep dependency resolution, tool compilation and generation in one build
# operation so the module cache is shared without exporting it as an artifact.
FROM generation-native AS generated
RUN --mount=from=generation-source,source=/out,target=.,rw \
    --mount=type=cache,target=/go/pkg/mod,id=moby-generate-modules,sharing=locked \
    --mount=type=cache,target=/root/.cache/go-build,id=moby-generate-build <<EOT
  set -ex
  go mod download
  go mod verify
  go install -v tool
  go build -v \
    -o /usr/bin/pluginrpc-gen \
    ./pkg/plugins/pluginrpc-gen
  export GOGO_PROTOBUF_DIR="$(go list -m -f '{{.Dir}}' github.com/gogo/protobuf)"
  test -f "$GOGO_PROTOBUF_DIR/gogoproto/gogo.proto"
  go generate -v ./...
  mkdir /out
  git ls-files -m --others --exclude-standard -z -- 'profiles/seccomp/default.json' '**/*.pb.go' > /tmp/generated-files
  tar --null -T /tmp/generated-files -cf /tmp/generated.tar
  tar -C /out -xf /tmp/generated.tar
EOT

FROM scratch AS generate-files
COPY --from=generated /out /

FROM generation-native AS validate-generate-files
RUN --mount=from=generation-source,source=/out,target=.,rw \
    --mount=type=bind,from=generated,source=/out,target=/generated-files <<EOT
  set -e
  git add -A
  if [ "$(ls -A /generated-files)" ]; then
    cp -rf /generated-files/* .
  fi
  diff=$(git status --porcelain -- 'profiles/seccomp/default.json' '**/*.pb.go')
  if [ -n "$diff" ]; then
    echo >&2 'ERROR: The result of "go generate" differs. Please update with "make generate-files"'
    echo "$diff"
    exit 1
  fi
EOT

# API documentation and validation tools.
FROM golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS go-alpine
ENV GOWORK=off GOFLAGS=-mod=readonly GOTOOLCHAIN=local \
    GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    GOPRIVATE="" GONOPROXY=none GONOSUMDB=none GOINSECURE=""
FROM go-alpine AS api-native
RUN apk add --no-cache \
    bash=5.3.9-r1 \
    gdbm=1.26-r0 \
    libbz2=1.0.8-r6 \
    libexpat=2.11.0-r0 \
    libffi=3.8.2-r0 \
    libfyaml=0.9.5-r1 \
    libgcc=15.2.0-r5 \
    libncursesw=6.6_p20260516-r0 \
    libpanelw=6.6_p20260516-r0 \
    libstdc++=15.2.0-r5 \
    make=4.4.1-r4 \
    mpdecimal=4.0.1-r0 \
    ncurses-terminfo-base=6.6_p20260516-r0 \
    py3-pathspec=1.1.1-r0 \
    py3-pathspec-pyc=1.1.1-r0 \
    py3-pip=26.1.2-r1 \
    py3-pip-pyc=26.1.2-r1 \
    py3-yaml=6.0.3-r2 \
    py3-yaml-pyc=6.0.3-r2 \
    pyc=3.14.10-r2 \
    python3=3.14.10-r2 \
    python3-ndbm=3.14.10-r3 \
    python3-pyc=3.14.10-r2 \
    python3-pycache-pyc0=3.14.10-r2 \
    readline=8.3.3-r1 \
    sqlite-libs=3.53.4-r0 \
    xz-libs=5.8.5-r0 \
    yaml=0.2.5-r2 \
    yamllint=1.38.0-r0 \
    yamllint-pyc=1.38.0-r0
# OpenAPI validation uses the complete, previously validated Python dependency set.
COPY api/requirements.txt /tmp/openapi-requirements.txt
RUN python3 -m venv /opt/openapi && \
    /opt/openapi/bin/pip install --require-hashes --no-cache-dir --no-deps -r /tmp/openapi-requirements.txt && \
    /opt/openapi/bin/pip check && \
    rm /tmp/openapi-requirements.txt
ENV PATH="/opt/openapi/bin:${PATH}"
CMD ["/bin/bash"]

# go-swagger
FROM api-native AS api-swagger
WORKDIR /tmp/swagger
ARG TARGETPLATFORM
RUN --mount=type=bind,source=tools/swagger,target=/tmp/swagger,ro \
    --mount=type=cache,target=/root/.cache/go-build,id=swagger-build-$TARGETPLATFORM \
    --mount=type=cache,target=/go/pkg/mod \
    go mod download && go mod verify && \
    CGO_ENABLED=0 go build -mod=readonly -o /go/bin/swagger github.com/go-swagger/go-swagger/cmd/swagger && \
    /go/bin/swagger version

# dev is a dev-environment to work with the api module.
FROM api-native AS api-dev
COPY --from=api-swagger /go/bin/swagger /usr/local/bin/swagger
WORKDIR /go/src/github.com/moby/moby/api
COPY api/scripts/swagger-spec/go.mod api/scripts/swagger-spec/go.sum ./scripts/swagger-spec/
RUN cd scripts/swagger-spec && go mod download && go mod verify

# Security analysis, isolated from the engine build.
FROM go-alpine AS govulncheck-native
WORKDIR /usr/src/moby
RUN apk add --no-cache jq=1.8.2-r0 moreutils=0.70-r1
RUN --mount=type=bind,source=tools/govulncheck,target=/tmp/govulncheck,ro \
    --mount=type=cache,target=/root/.cache \
    --mount=type=cache,target=/go/pkg/mod \
    cd /tmp/govulncheck && \
    go mod download && go mod verify && \
    go build -mod=readonly -o /go/bin/govulncheck golang.org/x/vuln/cmd/govulncheck

FROM govulncheck-native AS govulncheck-run
ARG FORMAT=text
RUN --mount=type=bind,target=.,rw <<EOT
  set -ex
  mkdir /out
  rc=0
  govulncheck -format ${FORMAT} ./... > /out/govulncheck.out || rc=$?
  cat /out/govulncheck.out
  # Exit status 3 means vulnerabilities were found and reported in text mode.
  [ "$rc" -eq 0 ] || [ "$rc" -eq 3 ]
EOT

FROM scratch AS govulncheck-output
COPY --from=govulncheck-run /out /

# Generate the Windows event message resource only when explicitly requested.
FROM base AS native-winresources
ARG TARGETPLATFORM
RUN apt-get update && xx-apt-get --no-install-recommends install -y binutils

FROM native-winresources AS winresources-build
WORKDIR /out
RUN --mount=type=bind,source=cmd/dockerd/winresources,target=/winresources \
    x86_64-w64-mingw32-windmc -v /winresources/event_messages.mc \
    && mv MSG00001.bin event_messages.bin

FROM scratch AS winresources
COPY --from=winresources-build /out /


# Shared signed base for the auxiliary Linux images.
FROM debian:trixie-slim@sha256:c85a2732e97694ea77237c61304b3bb410e0e961dd6ee945997a06c788c545bb AS auxiliary-runtime
COPY --from=base /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
RUN rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
COPY build/debian-trixie.sources /etc/apt/sources.list.d/debian.sources
COPY build/debian-apt.conf /etc/apt/apt.conf.d/99-moby-strict-update

FROM auxiliary-runtime AS native-test-fixtures
RUN apt-get update && apt-get install -y --no-install-recommends gcc libc6-dev \
    && rm -rf /var/lib/apt/lists/*

FROM native-test-fixtures AS nnp-test-build
WORKDIR /src
COPY contrib/nnp-test/nnp-test.c ./
RUN mkdir -p /build && gcc -g -Wall -static nnp-test.c -o /build/nnp-test

FROM auxiliary-runtime AS nnp-test
COPY --from=nnp-test-build --chmod=4755 /build/nnp-test /usr/bin/nnp-test

FROM native-test-fixtures AS syscall-test-build
ARG TARGETARCH
WORKDIR /src
COPY contrib/syscall-test/*.c contrib/syscall-test/exit32.s ./
RUN <<EOT
  set -ex
  mkdir /build
  for test in userns ns acct setuid setgid socket raw; do
      gcc -g -Wall -static "$test.c" -o "/build/$test-test"
  done
  if [ "$TARGETARCH" = amd64 ]; then
      gcc -s -m32 -nostdlib exit32.s -o /build/exit32-test
  fi
EOT

FROM auxiliary-runtime AS syscall-test
COPY --from=syscall-test-build /build/ /usr/bin/

# Resolve the shared root module once; each diagnostic tool compiles independently.
FROM base AS network-tools-modules
WORKDIR /usr/src/moby
COPY go.mod go.sum ./
COPY api/go.mod api/go.sum ./api/
COPY client/go.mod client/go.sum ./client/
RUN go mod download && go mod verify

FROM network-tools-modules AS network-diagnostic-build
ARG TARGETPLATFORM
RUN --mount=type=bind,target=.,rw \
    --mount=type=cache,target=/root/.cache/go-build,id=network-tools-$TARGETPLATFORM <<EOT
  set -ex
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/diagnosticClient ./daemon/libnetwork/cmd/diagnostic
  xx-verify --static /build/diagnosticClient
EOT

FROM network-tools-modules AS networkdb-test-build
ARG TARGETPLATFORM
RUN --mount=type=bind,target=.,rw \
    --mount=type=cache,target=/root/.cache/go-build,id=network-tools-$TARGETPLATFORM <<EOT
  set -ex
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/testMain ./daemon/libnetwork/cmd/networkdb-test
  xx-verify --static /build/testMain
EOT

FROM network-tools-modules AS network-ssd-build
ARG TARGETPLATFORM
RUN --mount=type=bind,target=.,rw \
    --mount=type=cache,target=/root/.cache/go-build,id=network-tools-$TARGETPLATFORM <<EOT
  set -ex
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -o /build/ssd ./daemon/libnetwork/cmd/ssd
  xx-verify --static /build/ssd
EOT

FROM auxiliary-runtime AS network-http-runtime
RUN apt-get update && apt-get install -y --no-install-recommends curl ca-certificates \
    && rm -rf /var/lib/apt/lists/*

FROM network-http-runtime AS network-diagnostic-client
COPY --from=network-diagnostic-build /build/diagnosticClient /usr/local/bin/diagnosticClient
ENTRYPOINT ["/usr/local/bin/diagnosticClient"]

FROM dind AS network-diagnostic-dind
RUN apt-get update && apt-get install -y --no-install-recommends curl \
    && rm -rf /var/lib/apt/lists/*
ENV DIND_CLIENT=true
COPY daemon/libnetwork/cmd/diagnostic/daemon.json /etc/docker/daemon.json
COPY --from=network-diagnostic-build /build/diagnosticClient /usr/local/bin/diagnosticClient

FROM network-http-runtime AS networkdb-test
WORKDIR /app
COPY --from=networkdb-test-build /build/testMain /app/testMain
ENTRYPOINT ["/app/testMain"]

FROM auxiliary-runtime AS network-ssd
RUN apt-get update && apt-get install -y --no-install-recommends iptables \
    && rm -rf /var/lib/apt/lists/*
COPY --from=network-ssd-build /build/ssd /usr/local/bin/ssd
ENTRYPOINT ["/usr/local/bin/ssd"]

FROM network-ssd AS network-support
RUN apt-get update && apt-get install -y --no-install-recommends \
    util-linux iproute2 iputils-ping ipvsadm conntrack jq bash \
    && rm -rf /var/lib/apt/lists/*
COPY --from=dockercli /build/docker /usr/local/bin/docker
COPY --chmod=0755 daemon/libnetwork/support/support.sh /usr/local/bin/network-support
ENTRYPOINT ["/usr/local/bin/network-support"]

# usage:
# > make shell
# > SYSTEMD=true make shell
FROM dev-base AS dev
COPY --link . .
