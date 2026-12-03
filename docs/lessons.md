# Lessons learned

Short write-ups of things that broke or surprised me, and what changed because of them.

### Docker-published ports bypass the firewall
ufw was set to default-deny, yet every `ports:` entry was reachable from outside: Docker
writes its own iptables rules ahead of ufw's. **Rule since then:** web services get no
`ports:` at all (Traefik reaches them over the internal network), and anything that
must stay local binds to `127.0.0.1:` explicitly.

### Bots made ~194,000 SSH password attempts
SSH was forwarded for remote admin with password login still enabled. Nobody got in,
but the log was a wall of attempts. Now: keys only, no root, `MaxAuthTries 3`,
fail2ban with a LAN allowlist.

### The GPU that changed names
Jellyfin's hardware transcoding broke after a reboot: `/dev/dri/renderD128`, which used
to be the Intel iGPU, was suddenly the NVIDIA card. Render-node numbering is not
stable across boots. The fix is the stable path
`/dev/dri/by-path/pci-0000:00:02.0-render`, and not renaming nodes inside containers
(VA-API breaks if a node doesn't keep its real name).

### Home Assistant was being SIGKILLed on every restart
Docker gives a container 10 s to stop; Home Assistant needs 20–30 s. Every restart was
a kill, the database logged an unclean shutdown on every boot, and restored state was
silently stale. `stop_grace_period: 60s`.

### Photo uploads failing with HTTP 500
After an Immich upgrade every upload failed. The machine-learning container sat on an
`internal: true` network, and the new version downloads its OCR/CLIP models on first
use: no internet, no model, 500. Gave it a second, egress-only network.

### When DNS is down, everything is "down"
The router hands out the server as the LAN's DNS (Technitium). If that container is
down, the whole house loses name resolution and every service *looks* dead. Knowing
this turns a scary outage into "restart DNS, or use IPs".

### Two DNS servers, one port 53
libvirt's dnsmasq for VMs couldn't bind :53 because Technitium already owned it. The
VM network now runs without its own DNS and hands out an address Docker forwards to
Technitium.

### Hybrid CPUs and VMs
A VM with `host-passthrough` CPU crashed on an Intel CPU with performance + efficiency
cores. `host-model` is stable.

### Suspend that never resumed
Automatic idle-suspend on the GPU box worked once and then hung on resume, taking it
offline until someone pressed the power button (it is at my uncle's place). Sleep
targets are now masked; it runs 24/7 with a 285 W power cap instead.

### systemd killed my background jobs
A oneshot unit started background agent sessions, and systemd killed them the moment
the unit exited, so tasks silently never ran. `KillMode=process`.

### Migrating a whole server
Moving ~45 containers from an old OptiPlex to the new box: copied the tree 1:1, pulled
every image at the **exact same digest**, swapped IPs in one cutover script, and kept
the old box as rollback until the backups ran on the new one.
