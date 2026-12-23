package dockerinit

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

// Exercise the installed docker-init artifact, not a particular implementation.
// This suite is part of the Linux integration matrix and also runs standalone.
func initCommand(t *testing.T, args ...string) (*exec.Cmd, *bytes.Buffer) {
	t.Helper()
	binary, err := exec.LookPath("docker-init")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	t.Cleanup(cancel)
	cmd := exec.CommandContext(ctx, binary, args...)
	cmd.WaitDelay = 2 * time.Second
	for _, value := range os.Environ() {
		if !strings.HasPrefix(value, "TINI_") {
			cmd.Env = append(cmd.Env, value)
		}
	}
	stderr := new(bytes.Buffer)
	cmd.Stderr = stderr
	return cmd, stderr
}

func checkExit(t *testing.T, err error, want int, stderr *bytes.Buffer) {
	t.Helper()
	if err == nil && want == 0 {
		return
	}
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.ExitCode() != want {
		t.Fatalf("exit: %v, want %d; stderr: %s", err, want, stderr)
	}
}

func TestExitContract(t *testing.T) {
	blocked := filepath.Join(t.TempDir(), "not-executable")
	if err := os.WriteFile(blocked, []byte("#!/bin/sh\nexit 0\n"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name string
		args []string
		code int
	}{
		{"zero", []string{"-s", "--", "sh", "-c", "exit 0"}, 0},
		{"nonzero", []string{"-s", "--", "sh", "-c", "exit 42"}, 42},
		{"signaled", []string{"-s", "--", "sh", "-c", "kill -TERM $$"}, 143},
		{"remap", []string{"-s", "-e", "42", "--", "sh", "-c", "exit 42"}, 0},
		{"remap signal", []string{"-s", "-e", "143", "--", "sh", "-c", "kill -TERM $$"}, 0},
		{"missing program", []string{"-s", "--", filepath.Join(t.TempDir(), "missing")}, 127},
		{"non-executable", []string{"-s", "--", blocked}, 126},
		{"missing arguments", nil, 1},
		{"invalid exit mapping", []string{"-e", "256", "--", "true"}, 1},
		{"invalid parent signal", []string{"-p", "INVALID", "--", "true"}, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cmd, stderr := initCommand(t, tc.args...)
			checkExit(t, cmd.Run(), tc.code, stderr)
		})
	}
}

func TestInformationalOptions(t *testing.T) {
	for _, flag := range []string{"--version", "-h", "-l"} {
		t.Run(flag, func(t *testing.T) {
			cmd, stderr := initCommand(t, flag)
			stdout, err := cmd.Output()
			checkExit(t, err, 0, stderr)
			if len(bytes.TrimSpace(stdout)) == 0 {
				t.Fatalf("%s returned no information", flag)
			}
		})
	}
}

// Read a readiness handshake before signaling the init. The shell's PID is
// its process-group ID under docker-init, which lets a failed test clean up.
func startChild(t *testing.T, cmd *exec.Cmd) (*bufio.Reader, int) {
	t.Helper()
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if cmd.ProcessState == nil {
			_ = cmd.Process.Kill()
			_ = cmd.Wait()
		}
	})
	if pipe, ok := stdout.(*os.File); ok {
		if err := pipe.SetReadDeadline(time.Now().Add(5 * time.Second)); err != nil {
			t.Fatal(err)
		}
	}
	reader := bufio.NewReader(stdout)
	line, err := reader.ReadString('\n')
	if err != nil {
		t.Fatalf("read child PID: %v", err)
	}
	pid, err := strconv.Atoi(strings.TrimSpace(line))
	if err != nil || pid <= 1 {
		t.Fatalf("invalid child PID %q", line)
	}
	t.Cleanup(func() {
		if t.Failed() {
			_ = syscall.Kill(-pid, syscall.SIGKILL)
		}
	})
	return reader, pid
}

func TestSignalForwarding(t *testing.T) {
	for _, tc := range []struct {
		name string
		sig  syscall.Signal
	}{
		{"TERM", syscall.SIGTERM},
		{"INT", syscall.SIGINT},
		{"USR1", syscall.SIGUSR1},
		{"USR2", syscall.SIGUSR2},
		{"PROF", syscall.SIGPROF},
		{"URG", syscall.SIGURG},
		{"WINCH", syscall.SIGWINCH},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cmd, stderr := initCommand(t, "-s", "--", "sh", "-c",
				`trap 'exit 47' "$1"; printf '%s\n' "$$"; while :; do sleep 0.05; done`, "sh", tc.name)
			startChild(t, cmd)
			if err := cmd.Process.Signal(tc.sig); err != nil {
				t.Fatal(err)
			}
			checkExit(t, cmd.Wait(), 47, stderr)
		})
	}
}

func TestProcessGroupForwarding(t *testing.T) {
	for _, env := range []bool{false, true} {
		t.Run(fmt.Sprintf("env=%t", env), func(t *testing.T) {
			marker := filepath.Join(t.TempDir(), "worker")
			args := []string{"-s"}
			if !env {
				args = append(args, "-g")
			}
			args = append(args, "--", "sh", "-c", `
trap 'wait "$worker"; exit 48' TERM
printf '%s\n' "$$"
sh -c 'trap '\''printf terminated > "$1"; exit 0'\'' TERM; echo worker-ready; while :; do sleep 0.05; done' sh "$1" &
worker=$!
wait "$worker"
`, "sh", marker)
			cmd, stderr := initCommand(t, args...)
			if env {
				cmd.Env = append(cmd.Env, "TINI_KILL_PROCESS_GROUP=1")
			}
			reader, _ := startChild(t, cmd)
			if ready, err := reader.ReadString('\n'); err != nil || ready != "worker-ready\n" {
				t.Fatalf("worker readiness: %q, %v", ready, err)
			}
			if err := cmd.Process.Signal(syscall.SIGTERM); err != nil {
				t.Fatal(err)
			}
			checkExit(t, cmd.Wait(), 48, stderr)
			data, err := os.ReadFile(marker)
			if err != nil || string(data) != "terminated" {
				t.Fatalf("worker did not receive signal: %q, %v", data, err)
			}
		})
	}
}

func TestOrphanReaping(t *testing.T) {
	for _, env := range []bool{false, true} {
		t.Run(fmt.Sprintf("env=%t", env), func(t *testing.T) {
			args := []string{"-w"}
			if !env {
				args = append(args, "-s")
			}
			// The intermediate shell exits before its background child. The
			// main shell stays alive until the adopted child's PID disappears.
			args = append(args, "--", "sh", "-c", `
pid=$(sh -c 'sleep 0.5 </dev/null >/dev/null 2>&1 & echo "$!"')
kill -0 "$pid" || exit 2
n=0
while kill -0 "$pid" 2>/dev/null; do
    n=$((n+1)); [ "$n" -lt 100 ] || exit 3
    sleep 0.05
done
`)
			cmd, stderr := initCommand(t, args...)
			if env {
				cmd.Env = append(cmd.Env, "TINI_SUBREAPER=1")
			}
			checkExit(t, cmd.Run(), 0, stderr)
			if !strings.Contains(stderr.String(), "Reaped zombie process") {
				t.Fatalf("missing reaping warning: %s", stderr)
			}
		})
	}
}

func TestParentDeathSignal(t *testing.T) {
	const helper = "DOCKER_INIT_CONTRACT_PARENT"
	if binary := os.Getenv(helper); binary != "" {
		runtime.LockOSThread()
		cmd := exec.Command(binary, "-s", "-p", "SIGTERM", "--", "sh", "-c", `
trap 'echo terminated; exit 0' TERM
printf '%s\n' "$$"
while :; do sleep 0.05; done
`)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		var b [1]byte
		if _, err := os.Stdin.Read(b[:]); err != nil {
			t.Fatal(err)
		}
		// Do not wait: the kernel must notify docker-init of this exit.
		os.Exit(0)
	}
	binary, err := exec.LookPath("docker-init")
	if err != nil {
		t.Fatal(err)
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, self, "-test.run=^TestParentDeathSignal$")
	cmd.WaitDelay = 2 * time.Second
	cmd.Env = append(os.Environ(), helper+"="+binary)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	defer stdin.Close()
	reader, _ := startChild(t, cmd)
	if _, err := stdin.Write([]byte{1}); err != nil {
		t.Fatal(err)
	}
	if line, err := reader.ReadString('\n'); err != nil || line != "terminated\n" {
		t.Fatalf("parent death signal not forwarded: %q, %v", line, err)
	}
	checkExit(t, cmd.Wait(), 0, &stderr)
}

func TestForegroundTerminal(t *testing.T) {
	const helper = "DOCKER_INIT_CONTRACT_TTY"
	if os.Getenv(helper) == "1" {
		var foreground int32
		if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, os.Stdin.Fd(), syscall.TIOCGPGRP, uintptr(unsafe.Pointer(&foreground))); errno != 0 {
			t.Fatal(errno)
		}
		if int(foreground) != syscall.Getpgrp() {
			t.Fatalf("foreground group=%d, child group=%d", foreground, syscall.Getpgrp())
		}
		return
	}
	master, err := os.OpenFile("/dev/ptmx", os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer master.Close()
	var unlock int32
	if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, master.Fd(), syscall.TIOCSPTLCK, uintptr(unsafe.Pointer(&unlock))); errno != 0 {
		t.Fatal(errno)
	}
	var number uint32
	if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, master.Fd(), syscall.TIOCGPTN, uintptr(unsafe.Pointer(&number))); errno != 0 {
		t.Fatal(errno)
	}
	slave, err := os.OpenFile(fmt.Sprintf("/dev/pts/%d", number), os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer slave.Close()
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	cmd, stderr := initCommand(t, "-s", "--", self, "-test.run=^TestForegroundTerminal$")
	cmd.Env = append(cmd.Env, helper+"=1")
	cmd.Stdin = slave
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true, Ctty: 0}
	checkExit(t, cmd.Run(), 0, stderr)
}
