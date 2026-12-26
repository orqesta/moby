variable "DOCKER_DEBUG" {
  default = ""
}
variable "DOCKER_STATIC" {
  default = "1"
}
variable "DOCKER_LDFLAGS" {
  default = ""
}
variable "DOCKER_BUILDTAGS" {
  default = ""
}
variable "DOCKER_GITCOMMIT" {
  default = null
}

# Docker version such as 23.0.0-dev. Automatically generated through Git ref.
variable "VERSION" {
  default = ""
}

# The platform name, such as "Docker Engine - Community".
variable "PLATFORM" {
  default = ""
}

# The product name, used to set version.ProductName, which is used to set
# BuildKit's ExportedProduct variable in order to show useful error messages
# to users when a certain version of the product doesn't support a BuildKit feature.
variable "PRODUCT" {
  default = ""
}

# Sets the version.DefaultProductLicense string, such as "Community Engine".
# This field can contain a summary of the product license of the daemon if a
# commercial license has been applied to the daemon.
variable "DEFAULT_PRODUCT_LICENSE" {
  default = ""
}

# The name of the packager (e.g. "Docker, Inc."). This used to set CompanyName
# in the manifest.
variable "PACKAGER_NAME" {
  default = ""
}

# Special target: https://github.com/docker/metadata-action#bake-definition
target "docker-metadata-action" {
  tags = ["moby-bin:local"]
}

# Defines the output folder
variable "DESTDIR" {
  default = ""
}
function "bindir" {
  params = [defaultdir]
  result = DESTDIR != "" ? DESTDIR : "./bundles/${defaultdir}"
}

target "_common" {
  args = {
    BUILDKIT_CONTEXT_KEEP_GIT_DIR = 1
    DOCKER_DEBUG = DOCKER_DEBUG
    DOCKER_STATIC = DOCKER_STATIC
    DOCKER_LDFLAGS = DOCKER_LDFLAGS
    DOCKER_BUILDTAGS = DOCKER_BUILDTAGS
    DOCKER_GITCOMMIT = DOCKER_GITCOMMIT
    VERSION = VERSION
    PLATFORM = PLATFORM
    PRODUCT = PRODUCT
    DEFAULT_PRODUCT_LICENSE = DEFAULT_PRODUCT_LICENSE
    PACKAGER_NAME = PACKAGER_NAME
  }
}

group "default" {
  targets = ["binary"]
}

target "_platforms" {
  platforms = [
    "linux/amd64",
    "linux/arm/v5",
    "linux/arm/v6",
    "linux/arm/v7",
    "linux/arm64",
    "linux/ppc64le",
    "linux/s390x",
    "windows/amd64"
  ]
}

#
# build dockerd and docker-proxy
#

target "binary" {
  inherits = ["_common"]
  target = "binary"
  output = [bindir(DOCKER_STATIC == "1" ? "binary" : "dynbinary")]
}

target "dynbinary" {
  inherits = ["binary"]
  output = [bindir("dynbinary")]
  args = {
    DOCKER_STATIC = "0"
  }
}

target "binary-cross" {
  inherits = ["binary", "_platforms"]
}

target "binary-smoketest" {
  inherits = ["_common"]
  target = "smoketest"
  output = ["type=cacheonly"]
  platforms = [
    "linux/amd64",
    "linux/arm/v6",
    "linux/arm/v7",
    "linux/arm64",
    "linux/ppc64le",
    "linux/s390x"
  ]
}

#
# same as binary but with extra tools as well (containerd, runc, ...)
#

target "all" {
  inherits = ["_common"]
  target = "all"
  output = [bindir(DOCKER_STATIC == "1" ? "binary" : "dynbinary")]
}

target "all-cross" {
  inherits = ["all", "_platforms"]
}

# The single Dockerfile cross-compiles Windows test artifacts on a Linux builder.
target "windows-test-binaries" {
  inherits = ["_common"]
  target = "windows-test-binaries"
  platforms = ["windows/amd64"]
  args = {
    DOCKER_STATIC = "1"
  }
  output = [bindir("windows-test-binaries")]
}

target "windows-buildkit-binaries" {
  inherits = ["windows-test-binaries"]
  target = "windows-buildkit-binaries"
  output = [bindir("windows-buildkit-binaries")]
}

# Reporting and test discovery run on Linux CI hosts, including the Windows workflow.
target "ci-tools-amd64" {
  target = "ci-tools"
  platforms = ["linux/amd64"]
  output = [bindir("ci-tools-amd64")]
}

target "ci-tools-arm64" {
  target = "ci-tools"
  platforms = ["linux/arm64"]
  output = [bindir("ci-tools-arm64")]
}

target "winresources" {
  target = "winresources"
  platforms = ["windows/amd64"]
  output = [bindir("winresources")]
}

# Export the pinned tools and fixtures for integration tests on a Linux host.
target "test-integration-deps" {
  inherits = ["_common"]
  target = "test-integration-deps"
  args = {
    DOCKER_STATIC = "1"
  }
  output = [bindir("test-integration-deps")]
}

#
# bin image
#

target "bin-image" {
  inherits = ["all", "docker-metadata-action"]
  output = ["type=docker"]
}

target "bin-image-cross" {
  inherits = ["bin-image"]
  output = ["type=image"]
  platforms = [
    "linux/amd64",
    "linux/arm/v6",
    "linux/arm/v7",
    "linux/arm64",
    "linux/ppc64le",
    "linux/s390x",
    "windows/amd64"
  ]
}

#
# dind
#

target "dind" {
  inherits = ["_common"]
  target = "dind"
  tags = ["docker-dind"]
  output = ["type=docker"]
}

#
# dev
#

variable "SYSTEMD" {
  default = "false"
}

variable "FIREWALLD" {
  default = "false"
}

target "dev" {
  inherits = ["_common"]
  target = "dev"
  args = {
    SYSTEMD = SYSTEMD
    FIREWALLD = FIREWALLD
  }
  tags = ["docker-dev"]
  output = ["type=docker"]
}

#
# govulncheck
#

variable "GOVULNCHECK_FORMAT" {
  default = null
}

target "govulncheck" {
  inherits = ["_common"]
  target = "govulncheck-output"
  args = {
    FORMAT = GOVULNCHECK_FORMAT
  }
  no-cache-filter = ["govulncheck-run"]
  output = ["${DESTDIR}"]
}

# Auxiliary Linux images share the root Dockerfile and pinned native base.
target "nnp-test" {
  inherits = ["_common"]
  target = "nnp-test"
  tags = ["orqesta/nnp-test:local"]
  output = ["type=docker"]
}

target "syscall-test" {
  inherits = ["_common"]
  target = "syscall-test"
  tags = ["orqesta/syscall-test:local"]
  output = ["type=docker"]
}

target "network-diagnostic-client" {
  inherits = ["_common"]
  target = "network-diagnostic-client"
  tags = ["orqesta/network-diagnostic-client:local"]
  output = ["type=docker"]
}

target "network-diagnostic-dind" {
  inherits = ["_common"]
  target = "network-diagnostic-dind"
  tags = ["orqesta/network-diagnostic-dind:local"]
  output = ["type=docker"]
}

target "networkdb-test" {
  inherits = ["_common"]
  target = "networkdb-test"
  tags = ["orqesta/networkdb-test:local"]
  output = ["type=docker"]
}

target "network-ssd" {
  inherits = ["_common"]
  target = "network-ssd"
  tags = ["orqesta/network-ssd:local"]
  output = ["type=docker"]
}

target "network-support" {
  inherits = ["_common"]
  target = "network-support"
  tags = ["orqesta/network-support:local"]
  output = ["type=docker"]
}
