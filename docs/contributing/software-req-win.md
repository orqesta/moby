# Build and test Moby on Windows

The root Dockerfile is the only project build definition. A Linux BuildKit worker cross-compiles the Windows engine, client and test tools from the same verified Go module manifests used for Linux. A Windows host with Windows container support runs the resulting binaries and native tests; it does not build a second development container.

## Build artifacts

From a checkout on a Linux BuildKit builder:

```sh
DESTDIR=./out docker buildx bake windows-test-binaries
```

Transfer the exported files to the Windows test host. The output includes dockerd.exe, docker.exe, docker-buildx.exe, containerd.exe, ctr.exe, containerd-shim-runhcs-v1.exe and gotestsum.exe. The BuildKit compatibility suite additionally uses the windows-buildkit-binaries target.

## Native tests

Use a Windows host with Git, Go 1.27.4, a native C compiler for CGO, and Windows container support for integration tests. From the repository checkout in PowerShell, with the exported gotestsum.exe in out:

```powershell
$env:GOPATH = (go env GOPATH)
$env:GOWORK = 'off'
$env:GOFLAGS = '-mod=readonly'
$env:GOTOOLCHAIN = 'local'
$env:CGO_ENABLED = '1'
New-Item -ItemType Directory -Force "$env:GOPATH/bin" | Out-Null
Copy-Item ./out/gotestsum.exe "$env:GOPATH/bin/gotestsum.exe"
go mod download
go mod verify
.\hack\make.ps1 -TestUnit
```

Run source validation with `hack\make.ps1 -DCO -PkgImports -GoFormat`. Integration and integration-cli tests require the built Windows engine and a native Windows container environment; the existing CI provisions that environment and passes the compiled artifacts to the test jobs. The independent busybox image is a test fixture built on the Windows daemon, not a Moby build environment.
