package main

import (
	"bytes"
	"syscall"
	"testing"
)

func TestCommandContract(t *testing.T) {
	for _, tc := range []struct {
		name string
		args []string
		code int
		out  string
	}{
		{"version", []string{"--VERSION"}, 0, "containerutility v0.9.0\n"},
		{"missing command", nil, invalidParameter, ""},
		{"unknown command", []string{"unknown"}, invalidParameter, ""},
		{"missing account", []string{"getaccountsid"}, invalidParameter, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var stdout, stderr bytes.Buffer
			if got := run(tc.args, &stdout, &stderr); got != tc.code || stdout.String() != tc.out || (stderr.Len() != 0) != (tc.code != 0) {
				t.Fatalf("exit=%d stdout=%q stderr=%q", got, stdout.String(), stderr.String())
			}
		})
	}
}

func TestAccountSID(t *testing.T) {
	const expected = "S-1-5-18"
	sid, err := syscall.StringToSid(expected)
	if err != nil {
		t.Fatal(err)
	}
	account, domain, _, err := sid.LookupAccount("")
	if err != nil {
		t.Fatal(err)
	}
	var stdout, stderr bytes.Buffer
	if got := run([]string{"GetAccountSID", domain + `\` + account}, &stdout, &stderr); got != 0 || stdout.String() != expected || stderr.Len() != 0 {
		t.Fatalf("exit=%d stdout=%q stderr=%q", got, stdout.String(), stderr.String())
	}
}

func TestLookupFailure(t *testing.T) {
	var stdout, stderr bytes.Buffer
	const account = "orqesta-nonexistent-account-453f26a9"
	_, _, _, err := syscall.LookupSID("", account)
	if err == nil {
		t.Fatal("unexpected existing test account")
	}
	var expected bytes.Buffer
	code := reportError(&expected, err)
	if got := run([]string{"getaccountsid", account}, &stdout, &stderr); got != code || got == 0 || stdout.Len() != 0 || stderr.Len() == 0 {
		t.Fatalf("exit=%d stdout=%q stderr=%q", got, stdout.String(), stderr.String())
	}
}
