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

For cluster-wide gossip comparison, publish the image built from this repository
to a registry accessible by the Swarm nodes, and supply its immutable digest
reference in SSD_IMAGE. The command creates a temporary global service, waits
for a hash from each desired node, compares the hashes, and removes that
service. Hashes use SHA-256 over a canonical representation of the advertised
service and task state (excluding node-local load-balancer indexes).

```sh
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
  -e SSD_IMAGE orqesta/network-ssd:local ov2 gossip-consistency
```

The internal gossip-hash command is invoked by that service with its node ID.
There is no Python runtime, pip installation, legacy external image, or
runtime source download.
