# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

ARG GO_VERSION=1.27.4

ARG FORMAT=text

FROM golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS base
ENV GOWORK=off GOFLAGS=-mod=readonly GOTOOLCHAIN=local \
    GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    GOPRIVATE="" GONOPROXY=none GONOSUMDB=none GOINSECURE=""
WORKDIR /usr/src/moby
RUN apk add --no-cache jq=1.8.2-r0 moreutils=0.70-r1
COPY tools/govulncheck/go.mod tools/govulncheck/go.sum /tmp/govulncheck/
RUN --mount=type=cache,target=/root/.cache \
    --mount=type=cache,target=/go/pkg/mod \
    cd /tmp/govulncheck && \
    go mod download && go mod verify && \
    go build -mod=readonly -o /go/bin/govulncheck golang.org/x/vuln/cmd/govulncheck && \
    rm -rf /tmp/govulncheck

FROM base AS run
ARG FORMAT
RUN --mount=type=bind,target=.,rw <<EOT
  set -ex
  mkdir /out
  rc=0
  govulncheck -format ${FORMAT} ./... > /out/govulncheck.out || rc=$?
  cat /out/govulncheck.out
  # Exit status 3 means vulnerabilities were found and reported in text mode.
  [ "$rc" -eq 0 ] || [ "$rc" -eq 3 ]
EOT

FROM scratch AS output
COPY --from=run /out /
