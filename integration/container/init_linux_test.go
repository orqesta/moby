package container

import (
	"context"
	"testing"
	"time"

	"github.com/moby/moby/client"
	"github.com/moby/moby/v2/integration/internal/container"
	"gotest.tools/v3/assert"
	"gotest.tools/v3/poll"
	"gotest.tools/v3/skip"
)

// Verify the engine's actual --init execution path in a private PID namespace.
func TestDockerInitPID1(t *testing.T) {
	skip.If(t, testEnv.DaemonInfo.OSType != "linux")
	ctx := setupTest(t)
	apiClient := testEnv.APIClient()
	for _, name := range []string{"TERM", "PROF"} {
		t.Run(name, func(t *testing.T) {
			enabled := true
			id := container.Run(ctx, t, apiClient, func(c *container.TestContainerConfig) {
				c.HostConfig.Init = &enabled
				c.Config.Cmd = []string{"sh", "-c", `
test "$PPID" = 1 || exit 2
trap 'exit 47' "$1"
echo init-ready
while :; do sleep 0.1; done
`, "sh", name}
			})
			poll.WaitOn(t, logsContains(ctx, apiClient, id, "init-ready"), poll.WithTimeout(30*time.Second))
			_, err := apiClient.ContainerKill(ctx, id, client.ContainerKillOptions{Signal: "SIG" + name})
			assert.NilError(t, err)
			poll.WaitOn(t, container.IsStopped(ctx, apiClient, id), poll.WithTimeout(30*time.Second))
			inspect, err := apiClient.ContainerInspect(ctx, id, client.ContainerInspectOptions{})
			assert.NilError(t, err)
			assert.Equal(t, inspect.Container.State.ExitCode, 47)
		})
	}
}

// The init and its one child must fit inside the configured task limit.
func TestDockerInitPidsLimit(t *testing.T) {
	skip.If(t, testEnv.DaemonInfo.OSType != "linux")
	skip.If(t, testEnv.DaemonInfo.CgroupDriver == "none")
	skip.If(t, !testEnv.DaemonInfo.PidsLimit)
	ctx, cancel := context.WithTimeout(setupTest(t), 30*time.Second)
	defer cancel()
	apiClient := testEnv.APIClient()
	enabled := true
	limit := int64(2)
	result := container.RunAttach(ctx, t, apiClient, func(c *container.TestContainerConfig) {
		c.HostConfig.Init = &enabled
		c.HostConfig.PidsLimit = &limit
		c.Config.Cmd = []string{"sh", "-c", "test \"$PPID\" = 1 && echo init-ready"}
	})
	assert.Equal(t, result.ExitCode, 0)
	assert.Equal(t, result.Stdout.String(), "init-ready\n")
}
