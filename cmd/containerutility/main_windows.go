// Windows Container Utility command contract, originally developed by
// Docker, Inc. (2017–2018), licensed under Apache-2.0.
// This Go implementation uses the Windows account lookup API directly.
package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"syscall"
)

const invalidParameter = 87 // ERROR_INVALID_PARAMETER

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

func run(args []string, stdout, stderr io.Writer) int {
	if len(args) != 0 {
		switch strings.ToLower(args[0]) {
		case "--version":
			fmt.Fprintln(stdout, "containerutility v0.9.0")
			return 0
		case "getaccountsid":
			if len(args) < 2 {
				fmt.Fprint(stderr, "Usage:  containerutility getaccountsid accountname\n\n")
				return invalidParameter
			}
			sid, _, _, err := syscall.LookupSID("", args[1])
			if err != nil {
				return reportError(stderr, err)
			}
			value, err := sid.String()
			if err != nil {
				return reportError(stderr, err)
			}
			fmt.Fprint(stdout, value)
			return 0
		}
	}
	fmt.Fprint(stderr, "Usage:  containerutility COMMAND\n\n"+
		"A utility for performing actions inside containers\n\n"+
		"Options:\n  --version        Prints a version and then quits\n\n"+
		"Commands:\n  getaccountsid    Obtains the SID for the specified account\n\n")
	return invalidParameter
}

func reportError(stderr io.Writer, err error) int {
	fmt.Fprintln(stderr, err)
	var errno syscall.Errno
	if errors.As(err, &errno) && errno != 0 {
		return int(errno)
	}
	return 1
}
