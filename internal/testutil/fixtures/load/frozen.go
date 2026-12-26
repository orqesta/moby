package load

import (
	"context"
	"fmt"
	"os"

	cerrdefs "github.com/containerd/errdefs"
	"github.com/moby/moby/client"
	"github.com/moby/moby/client/pkg/jsonmessage"
	"go.opentelemetry.io/otel"
)

const frozenArchive = "/docker-frozen-images/images.tar"

// FrozenImagesLinux loads the build-time image archive into the daemon when
// required images are missing. It never acquires images from the network.
func FrozenImagesLinux(ctx context.Context, apiClient client.APIClient, images ...string) error {
	ctx, span := otel.Tracer("").Start(ctx, "LoadFrozenImages")
	defer span.End()

	var missing []string
	for _, image := range images {
		if _, err := apiClient.ImageInspect(ctx, image); err != nil {
			if !cerrdefs.IsNotFound(err) {
				return fmt.Errorf("inspect frozen image %s: %w", image, err)
			}
			missing = append(missing, image)
		}
	}
	if len(missing) == 0 {
		return nil
	}

	f, err := os.Open(frozenArchive)
	if err != nil {
		return fmt.Errorf("required build-time frozen image archive %s: %w", frozenArchive, err)
	}
	defer f.Close()
	resp, err := apiClient.ImageLoad(ctx, f, client.ImageLoadWithQuiet(true))
	if err != nil {
		return fmt.Errorf("load frozen image archive: %w", err)
	}
	defer resp.Close()
	if err := jsonmessage.DisplayStream(resp, os.Stdout); err != nil {
		return err
	}
	for _, image := range missing {
		if _, err := apiClient.ImageInspect(ctx, image); err != nil {
			return fmt.Errorf("required image %s missing after loading frozen archive: %w", image, err)
		}
	}
	return nil
}
