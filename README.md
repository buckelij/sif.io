# sif.io

## Service deployment

The checked-in service configuration supports two deployment targets. The
systemd units and Compose files describe a Linux host deployment; the
`config/{smtp,www}/production.yml` manifests describe Kubernetes deployments.
They are independent deployment methods.

### Linux host

The host deployment keeps the Git checkout at
`/opt/sif.io/github_buckelij_sif.io` and installs runtime files under
`/opt/sif.io`. Native services run as the `sifio` user:

| Service | systemd unit | Executable | Environment file |
| --- | --- | --- | --- |
| SMTP and webmail | `sifiosmtp.service` | `/opt/sif.io/smtp/sif.io/main` | `/opt/sif.io/smtp/etc/env` |
| Website | `sifiowww.service` | `/opt/sif.io/www/sif.io/main` | `/opt/sif.io/www/etc/env` |

Install the unit files from `config/services` into `/etc/systemd/system`, then
reload systemd and enable the required services:

```sh
sudo install -m 0644 config/services/sifiosmtp.service /etc/systemd/system/
sudo install -m 0644 config/services/sifiowww.service /etc/systemd/system/
sudo install -m 0644 config/services/sifiosmtp-socat.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now sifiosmtp.service sifiowww.service sifiosmtp-socat.service
```

`sifiosmtp-socat.service` publishes TCP port 25 and forwards it to the SMTP
service on `127.0.0.1:1025`.

Deploy application changes from the canonical checkout by building the
relevant Go executable for the host architecture. The output paths below are
runtime targets, not Git working trees; do not run Git commands from those
directories:

```sh
cd /opt/sif.io/github_buckelij_sif.io
git pull

go build -o /opt/sif.io/smtp/sif.io/main ./cmd/smtp
sudo systemctl restart sifiosmtp.service

go build -o /opt/sif.io/www/sif.io/main ./cmd/www
sudo systemctl restart sifiowww.service
```

The runtime directories may contain older source copies from previous
deployments, but systemd runs only their `main` executables. A binary built in
one of those copies appears as an untracked `main` file in that copy's Git
status.

When a unit file changes, reinstall it, run `sudo systemctl daemon-reload`,
then restart the affected unit. Keep `/opt/sif.io/{smtp,www}/etc/env` outside
source control and restrict it to the service user because it contains runtime
configuration and secrets.

### Docker services

Caddy and the Bluesky PDS run through systemd-managed Docker Compose projects.
Both require Docker to be running. Install their units as above, then enable
them:

```sh
sudo install -m 0644 config/services/caddy.service /etc/systemd/system/
sudo install -m 0644 config/services/pds.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now caddy.service pds.service
```

Caddy reads its Compose configuration from `/opt/sif.io/caddy/compose.yaml`,
mounts configuration from `/opt/sif.io/caddy/etc`, and stores persistent state
at `/opt/sif.io/caddy/data`. PDS persists data in `/pds` and reads its
environment from `/pds/pds.env`.

On the host, use `pdsadmin` to update the managed PDS/Caddy container stack. It
downloads the current PDS Compose file, pulls the PDS, Caddy, and Watchtower
images, and restarts PDS:

```sh
sudo pdsadmin update
```

Check the update using the systemd and container logs:

```sh
sudo journalctl --unit pds
sudo docker logs pds
```

The PDS Compose project also runs Watchtower, configured to check for updated
images nightly and remove old images after updates. Use the owning systemd
units to restart a service after changing its unit or mounted configuration.

`minecraft.service` is a standalone unit for an existing Bedrock installation
at `/opt/minecraft`; it runs as the `minecraft` user. Install it in the same
way and restart it after replacing the Bedrock server files:

```sh
sudo install -m 0644 config/services/minecraft.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now minecraft.service
sudo systemctl restart minecraft.service
```

### Updating host services

Run these commands on the Linux host described above, not from the Kubernetes
deployment. They assume the services are already installed.

#### Website and mail

Pull the latest source, test and build both services, then restart them. The
environment files under `/opt/sif.io/{smtp,www}/etc` are left unchanged:

```sh
(
  set -eu
  cd /opt/sif.io/github_buckelij_sif.io
  git pull --ff-only
  go test ./...
  go build -o /opt/sif.io/smtp/sif.io/main ./cmd/smtp
  go build -o /opt/sif.io/www/sif.io/main ./cmd/www
  sudo systemctl restart sifiosmtp.service sifiowww.service
  sudo systemctl --no-pager --full status sifiosmtp.service sifiowww.service
)
```

#### Bluesky PDS

Use the installed `pdsadmin` updater; do not remove `/pds`, which holds the
database, stored blobs, and `pds.env`:

```sh
sudo pdsadmin update &&
sudo docker logs --tail 50 pds
```

#### Minecraft Bedrock

Run the following in **Bash**, with `curl`, `jq`, `unzip`, and `tar` installed.
It automatically checks Minecraft's download API for the latest Linux server
version and uses its download URL. Download and validate the archive before
stopping the service, then back up the entire stopped installation outside
`/opt/minecraft`.

The extraction overwrites server binaries and bundled assets, but preserves
`worlds/`, `config/`, `server.properties`, `allowlist.json`, `permissions.json`,
and legacy `whitelist.json`. Files not supplied by the archive remain in place.
Any other customizations to bundled files are retained in the full backup;
reapply those deliberately rather than overwriting new server assets.

```bash
(
  set -euo pipefail
  BEDROCK_URL=$(
    curl --http1.1 -fsSL --max-time 30 \
      -A 'Mozilla/5.0' \
      'https://net-secondary.web.minecraft-services.net/api/v1.0/download/links' |
      jq -er '
        [.result.links[]
         | select(.downloadType == "serverBedrockLinux")
         | .downloadUrl]
        | if length == 1 then .[0]
          else error("Expected exactly one Bedrock Linux download URL")
          end
      '
  )
  BEDROCK_VERSION=$(
    printf '%s\n' "$BEDROCK_URL" |
      jq -Rer '
        capture("bedrock-server-(?<version>[0-9]+(?:\\.[0-9]+)+)\\.zip$")
        | .version
      '
  )
  printf 'Latest Bedrock Linux version: %s\n' "$BEDROCK_VERSION"
  download_dir=$(mktemp -d)
  trap 'rm -f "$download_dir/bedrock.zip"; rmdir "$download_dir"' EXIT
  curl --http1.1 --fail --location --proto '=https' --proto-redir '=https' \
    -A 'Mozilla/5.0' \
    "$BEDROCK_URL" -o "$download_dir/bedrock.zip"
  unzip -tq "$download_dir/bedrock.zip"

  backup_dir=$(sudo mktemp -d /opt/minecraft-backup.XXXXXXXX)
  printf 'Bedrock backup directory: %s\n' "$backup_dir"
  sudo systemctl stop minecraft.service
  sudo tar -C /opt/minecraft -czf "$backup_dir/server.tar.gz" .
  sudo unzip -oq "$download_dir/bedrock.zip" -d /opt/minecraft \
    -x 'worlds' 'worlds/*' 'config' 'config/*' \
       'server.properties' 'allowlist.json' 'permissions.json' 'whitelist.json'
  sudo chown -R minecraft:minecraft /opt/minecraft
  sudo chmod u+x /opt/minecraft/bedrock_server
  sudo systemctl start minecraft.service
  sudo systemctl --no-pager --full status minecraft.service
  sudo journalctl --unit minecraft.service --no-pager -n 50
)
```

Check the startup logs and connect to the existing world before considering
the update complete. Keep the printed backup directory until the update is
confirmed. If backup or extraction fails, the command stops and leaves the
service stopped; resolve the error before starting it. For rollback, stop the
service and restore the **entire** saved installation, not just the old binary:
a new server version may have changed the world format.

### Kubernetes

The SMTP and website Dockerfiles build ARM64 images and run their test suites
during the image build. The Kubernetes manifests reference immutable image tags
through the `GITHUB.SHA` placeholder. A deployment pipeline must replace that
placeholder and the `INJECTED_*` values before applying the manifest; do not
commit live credentials to these files.

After publishing the image to `sifiocr.azurecr.io`, apply the rendered manifest
and monitor the rollout:

```sh
kubectl apply -f rendered-smtp.yml
kubectl rollout status deployment/sifio-smtp

kubectl apply -f rendered-www.yml
kubectl rollout status deployment/sifio-www
```
Wait for each rollout command to complete successfully before considering its update deployed.

## Kanga Networking

### Tailscale exit node

tailscale up --advertise-exit-node --advertise-routes 0.0.0.0/0

### Routing

```
tee /usr/local/sbin/setup-router >/dev/null <<'EOF'
#!/bin/bash
set -e
# Bring up downstream interface
ip link set up dev enxa0cec8026b25
# Assign LAN address
ip addr replace 192.168.2.1/24 dev enxa0cec8026b25
# Enable forwarding
sysctl -w net.ipv4.ip_forward=1
# NAT
iptables -t nat -C POSTROUTING -o wlp1s0 -j MASQUERADE 2>/dev/null || \
iptables -t nat -A POSTROUTING -o wlp1s0 -j MASQUERADE
# Forwarding rules
iptables -C FORWARD -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
iptables -A FORWARD -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
iptables -C FORWARD -i enxa0cec8026b25 -o wlp1s0 -j ACCEPT 2>/dev/null || \
iptables -A FORWARD -i enxa0cec8026b25 -o wlp1s0 -j ACCEPT
exit 0
EOF

chmod +x /usr/local/sbin/setup-router

tee /etc/systemd/system/setup-router.service >/dev/null <<'EOF'
[Unit]
Description=Configure downstream interface and IPv4 forwarding rules
Wants=network-online.target tailscaled.service
Requires=sys-subsystem-net-devices-enxa0cec8026b25.device
After=network-online.target tailscaled.service sys-subsystem-net-devices-enxa0cec8026b25.device

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/setup-router
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now setup-router.service
```

## OOBII networking

### Tailscale relay

```
sudo tailscale set --relay-server-port=40000
```

### Tailscale Console Policy

```
{
	// Define grants that govern access for users, groups, autogroups, tags,
	// Tailscale IP addresses, and subnet ranges.
	"grants": [
		{"src": ["*"], "dst": ["*"], "ip": ["*"]},
    // Permit relay
		{
			"src": ["*"],
			"dst": ["100.96.233.61"],
			"app": {
				"tailscale.com/cap/relay": [],
			},
		},
	],
	// Define users and devices that can use Tailscale SSH.
	"ssh": [
		{
			"action": "check",
			"src":    ["autogroup:member"],
			"dst":    ["autogroup:self"],
			"users":  ["autogroup:nonroot", "root"],
		},
	],
}
```
