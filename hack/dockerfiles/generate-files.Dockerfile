# syntax=docker/dockerfile:1

ARG GO_VERSION=1.27.4
ARG BASE_DEBIAN_DISTRO=trixie

# The official compiler and standard schemas exist only in the generation build.
FROM golang:${GO_VERSION}-${BASE_DEBIAN_DISTRO} AS base
ENV GOWORK=off GOFLAGS=-mod=readonly GOTOOLCHAIN=local \
    GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    GOPRIVATE="" GONOPROXY=none GONOSUMDB=none GOINSECURE=""
RUN rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
COPY build/debian-trixie.sources /etc/apt/sources.list.d/debian-trixie.sources
RUN apt-get update && apt-get install -y --no-install-recommends protobuf-compiler libprotobuf-dev \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /usr/src/moby

FROM base AS src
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

FROM base AS tools
RUN --mount=from=src,source=/out,target=.,rw \
    --mount=type=cache,target=/root/.cache/go-build <<EOT
  set -ex
  go mod download
  go mod verify
  # Install only the tools declared in the root Go module.
  go install -v tool
  go build -v \
    -o /usr/bin/pluginrpc-gen \
    ./pkg/plugins/pluginrpc-gen
EOT

FROM tools AS generated
RUN --mount=from=src,source=/out,target=.,rw <<EOT
  set -ex
  go mod download
  go mod verify
  export GOGO_PROTOBUF_DIR="$(go list -m -f '{{.Dir}}' github.com/gogo/protobuf)"
  test -f "$GOGO_PROTOBUF_DIR/gogoproto/gogo.proto"
  go generate -v ./...
  mkdir /out
  git ls-files -m --others --exclude-standard -z -- 'profiles/seccomp/default.json' '**/*.pb.go' > /tmp/generated-files
  tar --null -T /tmp/generated-files -cf /tmp/generated.tar
  tar -C /out -xf /tmp/generated.tar
EOT

FROM scratch AS update
COPY --from=generated /out /

FROM base AS validate
RUN --mount=from=src,source=/out,target=.,rw \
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
