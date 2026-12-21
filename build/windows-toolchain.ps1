# Provision the pinned Windows toolchain outside the Go build.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

Function Download-File([string] $source, [string] $target, [string] $sha256) {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  Invoke-WebRequest -UseBasicParsing -Uri $source -OutFile $target
  if ((Get-FileHash -Algorithm SHA256 $target).Hash.ToLowerInvariant() -ne $sha256) { throw "Checksum mismatch: $source" }
}

setx /M PATH $('C:\git\cmd;C:\git\usr\bin;'+$Env:PATH+';C:\gcc\bin;C:\go\bin;C:\containerd\bin')
if ($LASTEXITCODE -ne 0) { throw 'Failed to configure toolchain PATH' }

Write-Host INFO: Downloading git...
$location='https://www.nuget.org/api/v2/package/GitForWindows/'+$Env:GIT_VERSION
Download-File $location C:\gitsetup.zip 'ac347f90855be7fc3abecfa81cf1e8bea87ad57c39aa1c605ef6c4cdc0b6dc64'

Write-Host INFO: Downloading go...
$dlGoVersion=$Env:GO_VERSION
Download-File "https://go.dev/dl/go${dlGoVersion}.windows-amd64.zip" C:\go.zip '178ab98950ac69ab25069307dc6ade79f3816e414cce95b4da166a115cde1e7e'

Write-Host INFO: Downloading compiler 1 of 3...
Download-File https://raw.githubusercontent.com/moby/docker-tdmgcc/ce3b4947068dbe69dac613f8b58ad834be783e00/gcc.zip C:\gcc.zip '9a21e0833152ec8dcac79150d3f0805b5d59843a4daaa39edd77f207cdd4d2df'

Write-Host INFO: Downloading compiler 2 of 3...
Download-File https://raw.githubusercontent.com/moby/docker-tdmgcc/ce3b4947068dbe69dac613f8b58ad834be783e00/runtime.zip C:\runtime.zip '3b6af988370bd02ae423fd9847cfeb5fe09155b385626e2fd4cef0d02f665813'

Write-Host INFO: Downloading compiler 3 of 3...
Download-File https://raw.githubusercontent.com/moby/docker-tdmgcc/ce3b4947068dbe69dac613f8b58ad834be783e00/binutils.zip C:\binutils.zip '2f524ceccab83d07eae43cb3529a8d51ad425a9b7f8c4069da07912a924a663d'

Write-Host INFO: Extracting git...
Expand-Archive C:\gitsetup.zip C:\git-tmp
New-Item -Type Directory C:\git | Out-Null
Move-Item C:\git-tmp\tools\* C:\git\.
Remove-Item -Recurse -Force C:\git-tmp

Write-Host INFO: Expanding go...
Expand-Archive C:\go.zip -DestinationPath C:\

Write-Host INFO: Expanding compiler 1 of 3...
Expand-Archive C:\gcc.zip -DestinationPath C:\gcc -Force
Write-Host INFO: Expanding compiler 2 of 3...
Expand-Archive C:\runtime.zip -DestinationPath C:\gcc -Force
Write-Host INFO: Expanding compiler 3 of 3...
Expand-Archive C:\binutils.zip -DestinationPath C:\gcc -Force

Write-Host INFO: Removing downloaded files...
Remove-Item C:\gcc.zip
Remove-Item C:\runtime.zip
Remove-Item C:\binutils.zip
Remove-Item C:\gitsetup.zip
Remove-Item C:\go.zip

$srcDir = 'C:\usr\src\moby\bundles'
Write-Host INFO: Ensuring existence of directory $srcDir...
New-Item -Force -ItemType Directory -Path $srcDir | Out-Null

Write-Host INFO: Configuring git core.autocrlf...
& C:\git\cmd\git config --global core.autocrlf true
if ($LASTEXITCODE -ne 0) { throw 'Failed to configure Git' }
