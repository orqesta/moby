# Build Windows runtime executables from the same verified Go module as Linux.
$ErrorActionPreference = 'Stop'
$env:CGO_ENABLED = '0'
$moduleDir = 'C:/moby-tools/containerd'
$binDir = 'C:/containerd/bin'
New-Item -ItemType Directory -Force $binDir | Out-Null
Push-Location $moduleDir
try {
    & go mod download
    if ($LASTEXITCODE -ne 0) { throw 'containerd module download failed' }
    & go mod verify
    if ($LASTEXITCODE -ne 0) { throw 'containerd module verification failed' }
    $tags = 'grpcnotrace urfave_cli_no_docs osusergo netgo static_build'
    $ldflags = '-X github.com/containerd/containerd/v2/version.Version=v2.4.2 -X github.com/containerd/containerd/v2/version.Revision=b7a25261e029d68978bbf290df0a62fc819b3c51 -X github.com/containerd/containerd/v2/version.Package=github.com/containerd/containerd/v2 -s -w'
    foreach ($command in @('containerd', 'ctr')) {
        & go build -mod=readonly -trimpath -tags $tags -ldflags $ldflags -o "$binDir/$command.exe" "github.com/containerd/containerd/v2/cmd/$command"
        if ($LASTEXITCODE -ne 0) { throw "Failed to build $command" }
    }
    $shimDir = & go list -m -f '{{.Dir}}' github.com/Microsoft/hcsshim
    if ($LASTEXITCODE -ne 0 -or -not $shimDir) { throw 'hcsshim module unavailable' }
    Push-Location $shimDir
    try {
        & go mod download
        if ($LASTEXITCODE -ne 0) { throw 'hcsshim module download failed' }
        & go mod verify
        if ($LASTEXITCODE -ne 0) { throw 'hcsshim module verification failed' }
        & go build -mod=readonly -trimpath -o "$binDir/containerd-shim-runhcs-v1.exe" ./cmd/containerd-shim-runhcs-v1
        if ($LASTEXITCODE -ne 0) { throw 'Failed to build runhcs' }
    } finally {
        Pop-Location
    }
} finally {
    Pop-Location
}
