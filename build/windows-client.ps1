# Provision official Windows client executables independently of Go compilation.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$destination = 'C:\moby-build-deps'
$cliUrl = 'https://download.docker.com/win/static/stable/x86_64/docker-25.0.5.zip'
$buildxUrl = 'https://github.com/docker/buildx/releases/download/v0.39.0/buildx-v0.39.0.windows-amd64.exe'
$tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString())
New-Item -ItemType Directory $tempDir | Out-Null
try {
    $archive = Join-Path $tempDir 'docker.zip'
    Invoke-WebRequest -UseBasicParsing -Uri $cliUrl -OutFile $archive
    if ((Get-FileHash -Algorithm SHA256 $archive).Hash.ToLowerInvariant() -ne 'f2fb3abbcb30f5b31523d0a7bea76ee82facd79f7ef701b16231cc340a75b06d') {
        throw 'Docker CLI checksum mismatch'
    }
    $buildx = Join-Path $tempDir 'docker-buildx.exe'
    Invoke-WebRequest -UseBasicParsing -Uri $buildxUrl -OutFile $buildx
    if ((Get-FileHash -Algorithm SHA256 $buildx).Hash.ToLowerInvariant() -ne 'b51a432f9013fe9b506e34df9eb4e3d2464350ddf792d579ce07f36cc57cb743') {
        throw 'Docker Buildx checksum mismatch'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $entry = $zip.Entries | Where-Object { $_.Name -eq 'docker.exe' }
        if (-not $entry) { throw "Cannot find docker.exe in $cliUrl" }
        $client = Join-Path $tempDir 'docker.exe'
        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $client, $true)
    } finally {
        $zip.Dispose()
    }
    New-Item -ItemType Directory -Force $destination | Out-Null
    Move-Item -Force $client (Join-Path $destination 'docker.exe')
    Move-Item -Force $buildx (Join-Path $destination 'docker-buildx.exe')
} finally {
    Remove-Item -Recurse -Force $tempDir
}
