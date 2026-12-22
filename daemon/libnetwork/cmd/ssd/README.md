# Swarm service driller (SSD)

Build the Go diagnostic tool from the root Dockerfile:

```sh
docker buildx bake network-ssd
```

The tool compares the local IPVS load-balancer state with Docker's service
inspection data. It requires the iptables/IPVS networking backend and access
to the host Docker socket and network namespaces.

```sh
docker run --rm --privileged --network host \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v /var/run/docker/netns:/var/run/docker/netns \
  orqesta/network-ssd:local ov2
```

For cluster-wide gossip comparison, publish the same SSD target to a registry
that the Swarm nodes can access. Build and push for all node architectures
when the cluster is heterogeneous. For example, using your existing registry:

```sh
docker buildx bake network-ssd \
  --set network-ssd.tags=registry.example/ssd:release \
  --set network-ssd.output=type=registry
docker pull registry.example/ssd:release
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
  registry.example/ssd:release ov2 gossip-consistency
```

The example registry and tag stand for the operator's published image.
SSD inspects its own running container and its content-addressed image ID
through the local Docker API, selects the matching repository digest, and
deploys that exact image to the Swarm nodes. No additional image environment
variable is needed. Use Docker's default container hostname. A local-only
image, an ambiguous digest, or a missing matching repository fails explicitly
before service creation; when several digests exist, run the exact published
digest reference.

The command creates a temporary global Linux service, waits for a hash
from each desired node, compares the hashes, and removes the service.
Hashes use SHA-256 over a canonical representation of advertised service
and task state, excluding node-local load-balancer indexes.

The internal gossip-hash command is invoked by that service with its node ID.
There is no Python runtime, pip installation, legacy external image, or
runtime source download.
