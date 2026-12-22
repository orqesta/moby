# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

ARG GO_VERSION=1.27.4

# External executables and cross-compilation helpers are fixed below.

ARG SYSTEMD="false"
ARG FIREWALLD="false"
ARG DOCKER_STATIC=1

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

# cross compilation helper
FROM --platform=$BUILDPLATFORM tonistiigi/xx:1.10.0@sha256:40fe21f44bb8cddf1eb1226db190d0a984118f62ee02a91b77d99448d28264a6 AS xx

# dummy stage to make sure the image is built for deps that don't support some
# architectures
FROM --platform=$BUILDPLATFORM busybox@sha256:a46257e06c82ad85242d0d38077d0a52d9896389ca60a1a59d3463db586e5fa4 AS build-dummy
RUN mkdir -p /build
FROM scratch AS binary-dummy
COPY --from=build-dummy /build /build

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
COPY tools/registry/go.mod tools/registry/go.sum ./
ARG TARGETPLATFORM
RUN --mount=type=cache,target=/go/pkg/mod \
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
COPY tools/delve/go.mod tools/delve/go.sum ./
ARG TARGETPLATFORM
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -o /build/dlv github.com/go-delve/delve/cmd/dlv
  xx-verify /build/dlv
EOT

FROM binary-dummy AS delve-unsupported
FROM delve-${DELVE_SUPPORTED} AS delve

FROM base AS gowinres
WORKDIR /usr/src/moby-tool
COPY tools/winres/go.mod tools/winres/go.sum ./
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/go-winres github.com/tc-hib/go-winres
EOT

# containerd and its Linux shim are Go commands with their own locked module.
FROM native-compiler AS containerd-build
WORKDIR /usr/src/moby-tool
COPY tools/containerd/go.mod tools/containerd/go.sum ./
ARG TARGETPLATFORM
ARG DOCKER_STATIC
RUN --mount=type=cache,target=/go/pkg/mod \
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
COPY tools/runhcs/go.mod tools/runhcs/go.sum ./
ARG TARGETPLATFORM
RUN --mount=type=cache,target=/go/pkg/mod \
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
COPY tools/lint/go.mod tools/lint/go.sum ./
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/golangci-lint github.com/golangci/golangci-lint/v2/cmd/golangci-lint
EOT
FROM base AS gotestsum
WORKDIR /usr/src/moby-tool
COPY tools/gotestsum/go.mod tools/gotestsum/go.sum ./
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/gotestsum gotest.tools/gotestsum
EOT
FROM base AS shfmt
WORKDIR /usr/src/moby-tool
COPY tools/shfmt/go.mod tools/shfmt/go.sum ./
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/shfmt mvdan.cc/sh/v3/cmd/shfmt
EOT
FROM base AS gopls
WORKDIR /usr/src/moby-tool
COPY tools/gopls/go.mod tools/gopls/go.sum ./
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 go build -mod=readonly -o /build/gopls golang.org/x/tools/gopls
EOT

# Acquire the exact CLI source through the already verified module graph.
# The Go module archive excludes vendor; the upstream vendor.mod/vendor.sum
# describe its own native module graph and are promoted only in this stage.
FROM base AS dockercli-source
WORKDIR /usr/src/moby-tool
COPY tools/buildx/go.mod tools/buildx/go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod <<EOT
  set -ex
  test "$(go list -m -f '{{.Version}}' github.com/docker/cli)" = v29.9.3+incompatible
  go mod download github.com/docker/cli
  go mod verify
  cp -a "$(go list -m -f '{{.Dir}}' github.com/docker/cli)" /usr/src/dockercli
  chmod -R u+w /usr/src/dockercli
  cd /usr/src/dockercli
  test ! -d vendor
  test ! -e go.mod
  test ! -e go.sum
  mv vendor.mod go.mod
  mv vendor.sum go.sum
EOT

FROM base AS dockercli
WORKDIR /usr/src/dockercli
COPY --from=dockercli-source /usr/src/dockercli/ ./
ARG TARGETPLATFORM
ARG BUILDPLATFORM
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=dockercli-build-$TARGETPLATFORM <<EOT
  set -ex
  sha256sum go.mod go.sum > /tmp/cli-manifests.sha256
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
  sha256sum -c /tmp/cli-manifests.sha256
  rm /tmp/cli-manifests.sha256
EOT

FROM base AS dockercli-integration
WORKDIR /usr/src/moby-tool
COPY tools/dockercli-integration/go.mod tools/dockercli-integration/go.sum ./
ARG TARGETPLATFORM
RUN --mount=type=cache,target=/go/pkg/mod \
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
COPY tools/runc/go.mod tools/runc/go.sum ./
ARG TARGETPLATFORM
ARG DOCKER_STATIC
RUN --mount=type=cache,target=/go/pkg/mod \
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

FROM runc-build AS runc-linux
FROM binary-dummy AS runc-windows
FROM runc-${TARGETOS} AS runc

# tini
FROM base AS tini-src
WORKDIR /usr/src/tini
# TINI_VERSION specifies the version of tini (docker-init) to build. This
# binary is used when starting containers with the `--init` option.
ADD https://github.com/krallin/tini.git?ref=v0.19.0&checksum=de40ad007797e0dcd8b7126f27bb87401d224240&keep-git-dir=1 .

FROM native-libc AS native-tini
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install -y --no-install-recommends cmake

FROM native-tini AS tini-build
WORKDIR /usr/src/tini
RUN --mount=from=tini-src,src=/usr/src/tini,rw <<EOT
  set -ex
  CC=$(xx-info)-gcc cmake .
  make tini-static
  xx-verify --static tini-static
  mkdir /build
  mv tini-static /build/docker-init
EOT

FROM tini-build AS tini-linux
FROM binary-dummy AS tini-windows
FROM tini-${TARGETOS} AS tini

# rootlesskit
FROM native-libc AS rootlesskit-build
WORKDIR /usr/src/moby-tool
COPY tools/rootlesskit/go.mod tools/rootlesskit/go.sum ./
ARG TARGETPLATFORM
ARG DOCKER_STATIC
RUN --mount=type=cache,target=/go/pkg/mod \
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

FROM rootlesskit-build AS rootlesskit-linux
FROM binary-dummy AS rootlesskit-windows
FROM rootlesskit-${TARGETOS} AS rootlesskit

# crun is built for the native development host, not the cross target.
FROM base AS native-crun

RUN --mount=type=cache,sharing=locked,id=moby-crun-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-crun-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install -y --no-install-recommends \
            autoconf \
            automake \
            build-essential \
            libcap-dev \
            libjson-c-dev \
            libprotobuf-c-dev \
            libseccomp-dev \
            libsystemd-dev \
            libtool \
            pkgconf \
            python3 \
            ;

FROM native-crun AS crun
WORKDIR /tmp/crun-build
ADD https://github.com/containers/crun.git?ref=1.31&checksum=a84965e1278d08d6c75d5b8a41a3e72a7a11fa5b&keep-git-dir=1 .
RUN ./autogen.sh && \
    ./configure --bindir=/build && \
    make -j install

# containerutility
FROM base AS containerutil-src
WORKDIR /usr/src/containerutil
ADD https://github.com/docker-archive/windows-container-utility.git?ref=aa1ba87e99b68e0113bd27ec26c60b88f9d4ccd9&checksum=aa1ba87e99b68e0113bd27ec26c60b88f9d4ccd9&keep-git-dir=1 .

FROM native-compiler AS native-containerutil
ARG TARGETPLATFORM
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && xx-apt-get install -y --no-install-recommends \
            g++ \
            libc6-dev

FROM native-containerutil AS containerutil-build
WORKDIR /usr/src/containerutil
RUN --mount=from=containerutil-src,src=/usr/src/containerutil,rw <<EOT
  set -ex
  CC="$(xx-info)-gcc" CXX="$(xx-info)-g++" make
  xx-verify --static containerutility.exe
  mkdir /build
  mv containerutility.exe /build/
EOT

FROM binary-dummy AS containerutil-linux
FROM containerutil-build AS containerutil-windows-amd64
FROM containerutil-windows-${TARGETARCH} AS containerutil-windows
FROM containerutil-${TARGETOS} AS containerutil
FROM base AS buildx
WORKDIR /usr/src/moby-tool
COPY tools/buildx/go.mod tools/buildx/go.sum ./
ARG TARGETPLATFORM
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=buildx-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -ldflags '-s -w -X github.com/docker/buildx/version.Version=v0.39.0 -X github.com/docker/buildx/version.Revision=360040a78d6113dc84e5d4dcdf0f438e1be7a41f -X github.com/docker/buildx/version.Package=github.com/docker/buildx' -o /buildx github.com/docker/buildx/cmd/buildx
  xx-verify --static /buildx
EOT

FROM base AS compose
WORKDIR /usr/src/moby-tool
COPY tools/compose/go.mod tools/compose/go.sum ./
ARG TARGETPLATFORM
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build,id=compose-build-$TARGETPLATFORM <<EOT
  set -ex
  go mod download
  go mod verify
  CGO_ENABLED=0 xx-go build -mod=readonly -trimpath -tags e2e -ldflags '-w -X github.com/docker/compose/v5/internal.Version=v5.7.1' -o /docker-compose github.com/docker/compose/v5/cmd
  xx-verify --static /docker-compose
EOT

FROM base AS dev-systemd-false
COPY --link --from=frozen-images /build/ /docker-frozen-images
COPY --link --from=delve         /build/ /usr/local/bin/
COPY --link --from=gowinres      /build/ /usr/local/bin/
COPY --link --from=tini          /build/ /usr/local/bin/
COPY --link --from=registry      /build/ /usr/local/bin/

COPY --link --from=gotestsum     /build/ /usr/local/bin/
COPY --link --from=golangci_lint /build/ /usr/local/bin/
COPY --link --from=shfmt         /build/ /usr/local/bin/
COPY --link --from=runc          /build/ /usr/local/bin/
COPY --link --from=containerd    /build/ /usr/local/bin/
COPY --link --from=rootlesskit   /build/ /usr/local/bin/
COPY --link --from=containerutil /build/ /usr/local/bin/
COPY --link --from=crun          /build/ /usr/local/bin/
COPY --link hack/dockerfile/etc/docker/  /etc/docker/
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

FROM dev-systemd-false AS dev-systemd-true
RUN --mount=type=cache,sharing=locked,id=moby-dev-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-dev-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install -y --no-install-recommends \
            dbus \
            dbus-user-session \
            systemd \
            systemd-sysv
ENTRYPOINT ["hack/dind-systemd"]

FROM dev-systemd-${SYSTEMD} AS dev-firewalld-false

FROM dev-systemd-true AS dev-firewalld-true
RUN --mount=type=cache,sharing=locked,id=moby-dev-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-dev-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install -y --no-install-recommends \
            firewalld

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
            libyajl2 \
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
            zstd
RUN --mount=type=cache,sharing=locked,id=moby-dev-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-dev-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install --no-install-recommends -y \
            gcc \
            pkg-config \
            libseccomp-dev \
            libsystemd-dev \
            yamllint
COPY --link --from=dockercli             /build/ /usr/local/cli
COPY --link --from=dockercli             /completion.bash /etc/bash_completion.d/docker
COPY --link --from=dockercli-integration /build/ /usr/local/cli-integration

# Complete the engine's native environment before resolving Go modules.
FROM native-seccomp AS native-engine
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && apt-get install --no-install-recommends -y \
            clang \
            lld \
            llvm \
            icoutils
ARG TARGETPLATFORM
RUN --mount=type=cache,sharing=locked,id=moby-native-aptlib,target=/var/lib/apt \
    --mount=type=cache,sharing=locked,id=moby-native-aptcache,target=/var/cache/apt \
        apt-get update && xx-apt-get install --no-install-recommends -y \
            libnftables-dev \
            libsystemd-dev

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
FROM scratch AS all
COPY --link --from=tini          /build/ /
COPY --link --from=runc          /build/ /
COPY --link --from=containerd    /build/ /
COPY --link --from=rootlesskit   /build/ /
COPY --link --from=containerutil /build/ /
COPY --link --from=build         /build  /

# Tools and fixtures for running integration tests directly on a Linux host.
# Build this for the host architecture; the Go toolchain and gotestsum run there.
# The daemon and tests are compiled on the host by hack/make.sh.
FROM scratch AS test-integration-deps
COPY --link --from=base          /usr/local/go/ /usr/local/go/
COPY --link --from=tini          /build/ /usr/local/bin/
COPY --link --from=runc          /build/ /usr/local/bin/
COPY --link --from=containerd    /build/ /usr/local/bin/
COPY --link --from=rootlesskit   /build/ /usr/local/bin/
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
RUN apt-get -o APT::Update::Error-Mode=any update && apt-get install -y --no-install-recommends \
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

# usage:
# > make shell
# > SYSTEMD=true make shell
FROM dev-base AS dev
COPY --link . .
