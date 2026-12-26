package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"os/signal"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/distribution/reference"
	"github.com/moby/ipvs"
	"github.com/moby/moby/api/pkg/stdcopy"
	"github.com/moby/moby/api/types/mount"
	"github.com/moby/moby/api/types/network"
	"github.com/moby/moby/api/types/swarm"
	"github.com/moby/moby/client"
	"github.com/moby/moby/v2/daemon/libnetwork/iptables"
	"github.com/opencontainers/go-digest"
	"github.com/vishvananda/netlink"
	"github.com/vishvananda/netns"
)

const (
	dockerSocket     = "/var/run/docker.sock"
	ingressNamespace = "/var/run/docker/netns/ingress_sbox"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := run(ctx, os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	if len(args) < 1 || len(args) > 2 {
		return errors.New("usage: ssd network-name [gossip-consistency]")
	}
	cli, err := client.New(client.WithHost("unix://" + dockerSocket))
	if err != nil {
		return err
	}
	defer cli.Close()
	name := args[0]
	if len(args) == 1 {
		if name == "ingress" {
			return checkNetwork(ctx, cli, name, true)
		}
		return errors.Join(checkNetwork(ctx, cli, name, false), checkNetwork(ctx, cli, "ingress", true))
	}
	switch args[1] {
	case "gossip-consistency":
		image, err := runningImage(ctx, cli)
		if err != nil {
			return err
		}
		return compareGossip(ctx, cli, name, image)
	case "gossip-hash":
		nodeID := os.Getenv("SSD_NODE_ID")
		if nodeID == "" {
			return errors.New("SSD_NODE_ID is required for gossip-hash")
		}
		result, err := cli.NetworkInspect(ctx, name, client.NetworkInspectOptions{Verbose: true})
		if err != nil {
			return err
		}
		hash, err := gossipHash(result.Network.Services)
		if err != nil {
			return err
		}
		fmt.Printf("Node id: %s gossip hash %s\n", nodeID, hash)
		<-ctx.Done()
		return nil
	default:
		return fmt.Errorf("unknown command %q", args[1])
	}
}

type backendSet map[netip.Addr]bool
type backends map[uint32]backendSet

func expectedBackends(services map[string]network.ServiceInfo) (backends, error) {
	out := make(backends)
	for name, svc := range services {
		if name == "" {
			continue
		}
		if svc.LocalLBIndex <= 0 || uint64(svc.LocalLBIndex) > uint64(^uint32(0)) {
			return nil, fmt.Errorf("service %s has invalid load-balancer index", name)
		}
		mark := uint32(svc.LocalLBIndex)
		if _, exists := out[mark]; exists {
			return nil, fmt.Errorf("duplicate load-balancer index %d", mark)
		}
		out[mark] = make(backendSet)
		for _, task := range svc.Tasks {
			if !task.EndpointIP.IsValid() {
				return nil, fmt.Errorf("service %s has invalid backend address", name)
			}
			out[mark][task.EndpointIP.Unmap()] = true
		}
	}
	return out, nil
}

func readBackends(namespace string) (backends, error) {
	handle, err := ipvs.New(namespace)
	if err != nil {
		return nil, err
	}
	defer handle.Close()
	services, err := handle.GetServices()
	if err != nil {
		return nil, err
	}
	out := make(backends)
	for _, svc := range services {
		if svc.FWMark == 0 {
			continue
		}
		destinations, err := handle.GetDestinations(svc)
		if err != nil {
			return nil, err
		}
		out[svc.FWMark] = make(backendSet)
		for _, dst := range destinations {
			addr, ok := netip.AddrFromSlice(dst.Address)
			if !ok {
				return nil, errors.New("invalid IPVS backend address")
			}
			out[svc.FWMark][addr.Unmap()] = true
		}
	}
	return out, nil
}

func sortedAddresses(set backendSet) []netip.Addr {
	out := make([]netip.Addr, 0, len(set))
	for addr := range set {
		out = append(out, addr)
	}
	slices.SortFunc(out, netip.Addr.Compare)
	return out
}

func compareBackends(expected, actual backends) error {
	var problems []error
	for mark, want := range expected {
		got, exists := actual[mark]
		if !exists {
			problems = append(problems, fmt.Errorf("LB index %d missing in IPVS", mark))
			continue
		}
		if !slices.Equal(sortedAddresses(want), sortedAddresses(got)) {
			problems = append(problems, fmt.Errorf("LB index %d: control-plane backends %v, kernel backends %v", mark, sortedAddresses(want), sortedAddresses(got)))
		}
	}
	for mark := range actual {
		if _, exists := expected[mark]; !exists {
			problems = append(problems, fmt.Errorf("LB index %d missing in control plane", mark))
		}
	}
	return errors.Join(problems...)
}

func checkNetwork(ctx context.Context, cli *client.Client, name string, ingress bool) error {
	fmt.Printf("Verifying LB programming for containers on network %s\n", name)
	result, err := cli.NetworkInspect(ctx, name, client.NetworkInspectOptions{Verbose: true})
	if err != nil {
		return err
	}
	if len(result.Network.Services) == 0 {
		fmt.Printf("Network %s has no services. Skipping check\n", name)
		return nil
	}
	expected, err := expectedBackends(result.Network.Services)
	if err != nil {
		return err
	}
	namespaces := make(map[string]string)
	var problems []error
	if ingress {
		namespaces["Ingress"] = ingressNamespace
		problems = append(problems, checkIngressPorts(result.Network.Services))
	} else {
		for id := range result.Network.Containers {
			container, err := cli.ContainerInspect(ctx, id, client.ContainerInspectOptions{})
			if err != nil {
				problems = append(problems, fmt.Errorf("inspect container %s: %w", id, err))
				continue
			}
			if container.Container.NetworkSettings == nil || container.Container.NetworkSettings.SandboxKey == "" {
				problems = append(problems, fmt.Errorf("container %s has no network namespace", id))
				continue
			}
			namespaces[container.Container.Name] = container.Container.NetworkSettings.SandboxKey
		}
	}
	for container, namespace := range namespaces {
		fmt.Printf("Verifying container %s...\n", container)
		actual, err := readBackends(namespace)
		if err == nil {
			err = compareBackends(expected, actual)
		}
		if err != nil {
			problems = append(problems, fmt.Errorf("%s: %w", container, err))
		} else {
			fmt.Println("IPVS backend programming OK")
		}
	}
	return errors.Join(problems...)
}

func ingressAddress() (netip.Addr, error) {
	ns, err := netns.GetFromPath(ingressNamespace)
	if err != nil {
		return netip.Addr{}, err
	}
	defer ns.Close()
	handle, err := netlink.NewHandleAt(ns)
	if err != nil {
		return netip.Addr{}, err
	}
	defer handle.Close()
	link, err := handle.LinkByName("eth1")
	if err != nil {
		return netip.Addr{}, err
	}
	addrs, err := handle.AddrList(link, netlink.FAMILY_V4)
	if err != nil {
		return netip.Addr{}, err
	}
	if len(addrs) != 1 {
		return netip.Addr{}, fmt.Errorf("expected one ingress gateway address, got %d", len(addrs))
	}
	addr, ok := netip.AddrFromSlice(addrs[0].IP)
	if !ok {
		return netip.Addr{}, errors.New("invalid ingress gateway address")
	}
	return addr.Unmap(), nil
}

func publishedPort(spec string) (string, string, error) {
	ports, protocol, ok := strings.Cut(spec, "/")
	if !ok {
		return "", "", fmt.Errorf("invalid port specification %q", spec)
	}
	published, target, ok := strings.Cut(ports, ":")
	if !ok {
		return "", "", fmt.Errorf("invalid port specification %q", spec)
	}
	for _, port := range []string{published, target} {
		value, err := strconv.ParseUint(port, 10, 16)
		if err != nil || value == 0 {
			return "", "", fmt.Errorf("invalid port specification %q", spec)
		}
	}
	protocol = strings.ToLower(protocol)
	switch protocol {
	case "tcp", "udp", "sctp":
		return published, protocol, nil
	default:
		return "", "", fmt.Errorf("unsupported port protocol %q", protocol)
	}
}

func checkIngressPorts(services map[string]network.ServiceInfo) error {
	addr, err := ingressAddress()
	if err != nil {
		return err
	}
	var problems []error
	for name, svc := range services {
		for _, entry := range svc.Ports {
			for _, spec := range strings.Split(entry, ",") {
				port, protocol, err := publishedPort(spec)
				if err != nil {
					problems = append(problems, fmt.Errorf("service %s: %w", name, err))
					continue
				}
				_, err = iptables.GetIptable(iptables.IPv4).Raw("-t", "nat", "-C", "DOCKER-INGRESS", "-p", protocol, "--dport", port, "-j", "DNAT", "--to-destination", net.JoinHostPort(addr.String(), port))
				if err != nil {
					problems = append(problems, fmt.Errorf("service %s: missing ingress DNAT for %s/%s: %w", name, port, protocol, err))
				}
			}
		}
	}
	return errors.Join(problems...)
}

func gossipHash(services map[string]network.ServiceInfo) (string, error) {
	type serviceState struct {
		VIP   netip.Addr
		Tasks []string
	}
	state := make(map[string]serviceState)
	for name, svc := range services {
		tasks := make([]string, 0, len(svc.Tasks))
		for _, task := range svc.Tasks {
			encoded, err := json.Marshal(task)
			if err != nil {
				return "", err
			}
			tasks = append(tasks, string(encoded))
		}
		slices.Sort(tasks)
		state[name] = serviceState{VIP: svc.VIP, Tasks: tasks}
	}
	encoded, err := json.Marshal(state)
	if err != nil {
		return "", err
	}
	hash := sha256.Sum256(encoded)
	return hex.EncodeToString(hash[:]), nil
}

// imageReference identifies the exact published image used by this container.
// A tag may point to a different image later. Only digests recorded for the
// actual image ID and the configured repository are eligible for deployment.
func imageReference(configured string, repoDigests []string) (string, error) {
	named, err := reference.ParseNormalizedNamed(configured)
	if err != nil {
		return "", fmt.Errorf("invalid running image reference: %w", err)
	}
	var selected string
	for _, value := range repoDigests {
		ref, err := reference.ParseNormalizedNamed(value)
		if err != nil {
			return "", fmt.Errorf("invalid image repository digest: %w", err)
		}
		canonical, ok := ref.(reference.Canonical)
		if !ok || canonical.Digest().Algorithm() != digest.SHA256 {
			return "", fmt.Errorf("invalid SHA-256 repository digest %q", value)
		}
		if ref.Name() != named.Name() {
			continue
		}
		if requested, ok := named.(reference.Canonical); ok && requested.Digest() != canonical.Digest() {
			continue
		}
		immutable, err := reference.WithDigest(reference.TrimNamed(ref), canonical.Digest())
		if err != nil {
			return "", err
		}
		if selected != "" && selected != immutable.String() {
			return "", fmt.Errorf("image %q has multiple matching registry digests; run the published SSD image by its immutable digest", configured)
		}
		selected = immutable.String()
	}
	if selected == "" {
		return "", fmt.Errorf("image %q has no matching registry digest; publish it before running gossip-consistency", configured)
	}
	return selected, nil
}

// Docker supplies the first twelve characters of the container ID as its
// default hostname. Verify that identity against the local daemon before
// looking up the actual image ID, never by a mutable tag.
func runningImage(ctx context.Context, cli *client.Client) (string, error) {
	hostname, err := os.Hostname()
	if err != nil {
		return "", err
	}
	if _, err := hex.DecodeString(hostname); err != nil || len(hostname) != 12 {
		return "", errors.New("gossip-consistency must run in a Docker container with its default hostname")
	}
	result, err := cli.ContainerInspect(ctx, hostname, client.ContainerInspectOptions{})
	if err != nil {
		return "", fmt.Errorf("inspect the running SSD container: %w", err)
	}
	c := result.Container
	if !strings.HasPrefix(c.ID, hostname) || c.Config == nil || c.Config.Hostname != hostname || c.State == nil || !c.State.Running || c.Image == "" {
		return "", errors.New("cannot establish the running SSD container identity")
	}
	image, err := cli.ImageInspect(ctx, c.Image)
	if err != nil {
		return "", fmt.Errorf("inspect the running SSD image: %w", err)
	}
	if image.ID != c.Image {
		return "", errors.New("running SSD image ID does not match image inspection")
	}
	return imageReference(c.Config.Image, image.RepoDigests)
}

func compareGossip(ctx context.Context, cli *client.Client, name, image string) (retErr error) {
	result, err := cli.ServiceCreate(ctx, client.ServiceCreateOptions{Spec: swarm.ServiceSpec{
		Annotations: swarm.Annotations{Name: fmt.Sprintf("ssd-gossip-%d", time.Now().UnixNano())},
		Mode:        swarm.ServiceMode{Global: &swarm.GlobalService{}},
		TaskTemplate: swarm.TaskSpec{
			Placement: &swarm.Placement{Constraints: []string{"node.platform.os == linux"}},
			ContainerSpec: &swarm.ContainerSpec{
				Image:  image,
				Args:   []string{name, "gossip-hash"},
				Env:    []string{"SSD_NODE_ID={{.Node.ID}}"},
				Mounts: []mount.Mount{{Type: mount.TypeBind, Source: dockerSocket, Target: dockerSocket}},
			},
		},
	}})
	if err != nil {
		return err
	}
	defer func() {
		cleanupCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 15*time.Second)
		defer cancel()
		_, err := cli.ServiceRemove(cleanupCtx, result.ID, client.ServiceRemoveOptions{})
		retErr = errors.Join(retErr, err)
	}()
	waitCtx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		services, err := cli.ServiceList(waitCtx, client.ServiceListOptions{Status: true, Filters: make(client.Filters).Add("id", result.ID)})
		if err != nil {
			return err
		}
		if len(services.Items) == 1 {
			status := services.Items[0].ServiceStatus
			if status != nil && status.DesiredTasks > 0 && status.RunningTasks == status.DesiredTasks {
				tasks, err := cli.TaskList(waitCtx, client.TaskListOptions{Filters: make(client.Filters).Add("service", result.ID).Add("desired-state", "running")})
				if err != nil {
					return err
				}
				nodes := make(map[string]bool)
				for _, task := range tasks.Items {
					if task.Status.State == swarm.TaskStateRunning && task.NodeID != "" {
						nodes[task.NodeID] = true
					}
				}
				if uint64(len(nodes)) == status.DesiredTasks {
					logs, err := cli.ServiceLogs(waitCtx, result.ID, client.ServiceLogsOptions{ShowStdout: true, ShowStderr: true})
					if err != nil {
						return err
					}
					var stdout, stderr bytes.Buffer
					_, err = stdcopy.StdCopy(&stdout, &stderr, logs)
					closeErr := logs.Close()
					if err := errors.Join(err, closeErr); err != nil {
						return err
					}
					if stderr.Len() > 0 {
						return fmt.Errorf("gossip task error: %s", stderr.String())
					}
					hashes := make(map[string]string)
					for _, line := range strings.Split(stdout.String(), "\n") {
						fields := strings.Fields(line)
						if len(fields) == 6 && fields[0] == "Node" && fields[1] == "id:" && fields[3] == "gossip" && fields[4] == "hash" && nodes[fields[2]] {
							digest, err := hex.DecodeString(fields[5])
							if err != nil || len(digest) != sha256.Size {
								return fmt.Errorf("invalid gossip hash for node %s", fields[2])
							}
							hashes[fields[2]] = fields[5]
						}
					}
					if len(hashes) == len(nodes) {
						var first string
						var mismatch bool
						ordered := make([]string, 0, len(hashes))
						for node := range hashes {
							ordered = append(ordered, node)
						}
						slices.Sort(ordered)
						for _, node := range ordered {
							hash := hashes[node]
							fmt.Printf("Node id: %s gossip hash %s\n", node, hash)
							if first != "" && hash != first {
								mismatch = true
							}
							first = hash
						}
						if mismatch {
							return errors.New("gossip state differs across nodes")
						}
						return nil
					}
				}
			}
		}
		select {
		case <-waitCtx.Done():
			return fmt.Errorf("waiting for gossip hashes: %w", waitCtx.Err())
		case <-ticker.C:
		}
	}
}
