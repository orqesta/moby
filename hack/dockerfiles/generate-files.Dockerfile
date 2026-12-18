# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

# The official compiler and standard schemas exist only in the generation build.
FROM golang:1.27.4-trixie@sha256:0265811751813d84b20ece57dc7af6c2f9832595c5e8dc3d138f05aca9f9bf28 AS base
ENV GOWORK=off GOFLAGS=-mod=readonly GOTOOLCHAIN=local \
    GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    GOPRIVATE="" GONOPROXY=none GONOSUMDB=none GOINSECURE=""
RUN rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
COPY build/debian-trixie.sources /etc/apt/sources.list.d/debian-trixie.sources
RUN apt-get update && apt-get install -y --no-install-recommends \
    protobuf-compiler=3.21.12-11+deb13u1 \
    libprotobuf-dev=3.21.12-11+deb13u1 \
    libprotobuf32t64=3.21.12-11+deb13u1 \
    libprotobuf-lite32t64=3.21.12-11+deb13u1 \
    libprotoc32t64=3.21.12-11+deb13u1 \
    zlib1g-dev=1:1.3.dfsg+really1.3.1-1+deb13u1 \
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

# Keep dependency resolution, tool compilation and generation in one build
# operation so the module cache is shared without exporting it as an artifact.
FROM base AS generated
RUN --mount=from=src,source=/out,target=.,rw \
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
