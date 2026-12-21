# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

FROM golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS base
ENV GOWORK=off GOFLAGS=-mod=readonly GOTOOLCHAIN=local \
    GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    GOPRIVATE="" GONOPROXY=none GONOSUMDB=none GOINSECURE=""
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
FROM base AS swagger
WORKDIR /tmp/swagger
COPY tools/swagger/go.mod tools/swagger/go.sum ./
ARG TARGETPLATFORM
RUN --mount=type=cache,target=/root/.cache/go-build,id=swagger-build-$TARGETPLATFORM \
    --mount=type=cache,target=/go/pkg/mod \
    go mod download && go mod verify && \
    CGO_ENABLED=0 go build -mod=readonly -o /go/bin/swagger github.com/go-swagger/go-swagger/cmd/swagger && \
    /go/bin/swagger version

# dev is a dev-environment to work with the api module.
FROM base AS dev
COPY --from=swagger /go/bin/swagger /usr/local/bin/swagger
WORKDIR /go/src/github.com/moby/moby/api
COPY api/scripts/swagger-spec/go.mod api/scripts/swagger-spec/go.sum ./scripts/swagger-spec/
RUN cd scripts/swagger-spec && go mod download && go mod verify
