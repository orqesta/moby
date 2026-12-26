This directory contains the integration-test and development-run operations
invoked by `hack/make.sh`. Engine compilation and installation are not bundle
operations. Build the engine with `cmd/engine-build` (directly in a native
test environment or through the root Dockerfile and Bake).

```bash
go run -mod=readonly ./cmd/engine-build -compiler go -mode dynamic -out bundles/engine
./hack/make.sh test-integration test-docker-py
```

Test reports remain in their corresponding `bundles/` directories. The test
driver does not remove the engine output directory.
