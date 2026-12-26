package container

import (
	"context"
	"testing"
	"time"

	"github.com/moby/moby/client"
	"github.com/moby/moby/v2/integration/internal/container"
	"gotest.tools/v3/assert"
	"gotest.tools/v3/skip"
)

// Exercise the independent OCI runtime configured in the development image.
func TestCrunRuntime(t *testing.T) {
	skip.If(t, testEnv.DaemonInfo.OSType != "linux")
	_, configured := testEnv.DaemonInfo.Runtimes["crun"]
	skip.If(t, !configured, "crun is not registered in this test environment")

	ctx, cancel := context.WithTimeout(setupTest(t), 30*time.Second)
	defer cancel()
	apiClient := testEnv.APIClient()
	result := container.RunAttach(ctx, t, apiClient,
		container.WithNetworkMode("none"),
		container.WithCmd("sh", "-c", "echo crun-ready; exit 42"),
		func(c *container.TestContainerConfig) {
			c.HostConfig.Runtime = "crun"
		},
	)
	assert.Equal(t, result.ExitCode, 42)
	assert.Equal(t, result.Stdout.String(), "crun-ready\n")
	inspect, err := apiClient.ContainerInspect(ctx, result.ContainerID, client.ContainerInspectOptions{})
	assert.NilError(t, err)
	assert.Equal(t, inspect.Container.HostConfig.Runtime, "crun")
}
