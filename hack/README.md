## About

This directory contains a collection of scripts used to build and manage this
repository. If there are any issues regarding the intention of a particular
script (or even part of a certain script), please reach out to us.
It may help us either refine our current scripts, or add on new ones
that are appropriate for a given use case.

## DinD (dind.sh)

DinD is a wrapper script which allows Docker to be run inside a Docker
container. DinD requires the container to
be run with privileged mode enabled.

## Generate Authors (generate-authors.sh)

Generates AUTHORS; a file with all the names and corresponding emails of
individual contributors. AUTHORS can be found in the home directory of
this repository.

## Build and test

The root Dockerfile and Bake define build targets. `cmd/engine-build` owns the
shared native and cross-compilation policy. `hack/make.sh` only dispatches
integration suites and development daemon sessions. It does not build or
install the engine. `hack/make.ps1` runs native Windows tests and validations.

Inside the development image, run integration tests with:

```bash
go run -mod=readonly ./cmd/engine-build -compiler go -mode dynamic -out bundles/engine
hack/make.sh test-integration test-docker-py
```

Run unit tests with `hack/test/unit`. See [testing documentation](/docs/contributing/test.md)
for the complete test workflow.

## Go dependencies

Moby uses standard Go Modules. The Go toolchain resolves dependencies from each module's `go.mod`, verifies downloads against `go.sum`, and caches modules outside the repository. No dependency installation script or vendored source tree is required.
