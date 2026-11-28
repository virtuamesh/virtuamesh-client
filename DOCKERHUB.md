# VirtuaMesh Client

Connect Linux hosts and containers to a **VirtuaMesh** network — a zero-trust virtual mesh built on WireGuard.
This image packages the official Linux client (CLI + local control API) and runs `virtuamesh up` on start.

- **Source** — official packages `virtuamesh-linux-{x64,arm64,arm}.tar.gz`, downloaded at build time from [virtuamesh.com/download](https://www.virtuamesh.com/download/).
- **Base** — Ubuntu 24.04 LTS (`mcr.microsoft.com/dotnet/runtime-deps:10.0-noble`).
- **Architectures** — `linux/amd64`, `linux/arm64`, `linux/arm/v7`.
- **Tags** — `<version>`, `1.0`, `latest`.

The client uses **userspace WireGuard** by default, so the host does not need the wireguard kernel module.

## Requirements

| Requirement | Why |
|---|---|
| `--device /dev/net/tun` | userspace WireGuard needs a TUN interface |
| `--cap-add NET_ADMIN` | create the interface and install routes |
| `--cap-add NET_RAW` | connectivity probes |
| `net.ipv4.ip_forward=1` | only when acting as a subnet router or exit node |

## Quick start

```bash
docker run -d --name virtuamesh-client \
  --cap-add NET_ADMIN --cap-add NET_RAW \
  --device /dev/net/tun \
  -v "$PWD/client-config:/etc/virtuamesh" \
  -v "$PWD/client-data:/var/lib/virtuamesh" \
  -e VIRTUAMESH_SERVER_URL=https://mesh.example.com:58443 \
  -e VIRTUAMESH_NETWORK_CODE=ABC123 \
  -e VIRTUAMESH_NODE_NAME=docker-01 \
  virtuamesh/virtuamesh-client:latest

docker exec -it virtuamesh-client virtuamesh status
```

A node must be registered before the tunnel can start. The entrypoint handles this automatically:

- invitation code → `VIRTUAMESH_NETWORK_CODE`
- account login → `VIRTUAMESH_EMAIL` + `VIRTUAMESH_PASSWORD` (+ `VIRTUAMESH_NETWORK_ID`)
- manually → `docker exec -it <container> virtuamesh login ...` then `virtuamesh register ...`

If no credentials are provided the container prints guidance and exits with code **78** (so orchestrators do not treat it as a crash loop).

## Ports

| Port | Proto | Purpose |
|------|-------|---------|
| 52399 | TCP | local control API (HTTP), bound to loopback by default |
| ephemeral UDP | outbound | WireGuard data path — no inbound port needed |

In practice this image **requires no published ports**: it dials out to the control plane and relay.

## Environment variables

| Variable | Default | Description |
|----------|---------|-------------|
| `VIRTUAMESH_SERVER_URL` | `https://control.virtuamesh.com` | Control-plane address |
| `VIRTUAMESH_NETWORK_CODE` | – | Invitation code for automatic registration |
| `VIRTUAMESH_NETWORK_ID` | – | Network GUID (with account login) |
| `VIRTUAMESH_EMAIL` / `VIRTUAMESH_PASSWORD` | – | Non-interactive login |
| `VIRTUAMESH_NODE_NAME` | container hostname | Node name shown in the console |
| `VIRTUAMESH_INTERFACE` | `virtuamesh0` | Virtual interface name |
| `VIRTUAMESH_MTU` | `1280` | MTU (keep ≤1280 across the public internet) |
| `VIRTUAMESH_WIREGUARD_MODE` | `userspace` | `userspace` or `kernel` (kernel needs `/lib/modules` + `SYS_MODULE`) |
| `VIRTUAMESH_LOG_LEVEL` | `info` | Log level written to config |
| `VIRTUAMESH_ALLOW_INSECURE` | `false` | Skip TLS verification (self-signed test servers only) |
| `VIRTUAMESH_LOCAL_API_BIND` | loopback | Set `0.0.0.0` to expose the local API (not recommended) |
| `VIRTUAMESH_CONFIG_DIR` / `VIRTUAMESH_DATA_DIR` | `/etc/virtuamesh` / `/var/lib/virtuamesh` | Config and state directories |

## Common patterns

**Share the tunnel with other containers** (they inherit the client's network namespace):

```yaml
services:
  client:
    image: virtuamesh/virtuamesh-client:latest
    cap_add: [NET_ADMIN, NET_RAW]
    devices: ["/dev/net/tun:/dev/net/tun"]
    environment:
      VIRTUAMESH_SERVER_URL: https://mesh.example.com:58443
      VIRTUAMESH_NETWORK_CODE: ABC123

  app:
    image: nginx:alpine
    network_mode: "service:client"
```

**Subnet router** — run with `network_mode: host`, advertise the subnet in the console, allow forwarding on the host.

**Exit node** — mark the node as exit node in the console, keep `net.ipv4.ip_forward=1` enabled.

## Persistence

```
/etc/virtuamesh/config.yaml   # node identity, virtual IP, interface settings
/var/lib/virtuamesh/          # private key, logs, audit trail, traffic history
```

Back up both directories to move a registered node to another host.

## Links

- Website — <https://www.virtuamesh.com>
- Downloads — <https://www.virtuamesh.com/download/>
- Documentation — <https://docs.virtuamesh.com/>
- Packaging repo / issues — <https://github.com/virtuamesh/virtuamesh-client>

## License

The image contains the official VirtuaMesh client binary and is distributed under the VirtuaMesh End User License Agreement. The Dockerfile, entrypoint and CI scripts in the packaging repository are Apache-2.0. See `NOTICE.md` for details.
