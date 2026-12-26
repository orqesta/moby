// Package winresources is used to embed Windows resources into dockerd.exe.
//
// These resources are used to provide:
// * Version information
// * An icon
// * A Windows manifest declaring Windows version support
// * Events message table
//
// The resource description is generated from resource-config.json and build
// metadata. The Windows build uses go-winres to produce the resource object.
package winresources
