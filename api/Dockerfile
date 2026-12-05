# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183

ARG GO_VERSION=1.27.4

FROM golang:1.27.4-alpine@sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280 AS base
ENV GOWORK=off GOFLAGS=-mod=readonly GOTOOLCHAIN=local \
    GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org \
    GOPRIVATE="" GONOPROXY=none GONOSUMDB=none GOINSECURE=""
RUN apk add --no-cache bash libfyaml make yamllint py3-pip
# OpenAPI validation, including its YAML parser.
ARG OPENAPI_SPEC_VALIDATOR_VERSION=0.9.0
ARG PYYAML_VERSION=6.0.2
RUN python3 -m venv /opt/openapi && \
    /opt/openapi/bin/pip install --no-cache-dir \
        "openapi-spec-validator==${OPENAPI_SPEC_VALIDATOR_VERSION}" \
        "PyYAML==${PYYAML_VERSION}"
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
RUN cd scripts/swagger-spec && go mod download
