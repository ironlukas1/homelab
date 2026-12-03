# Homelab

![containers](https://img.shields.io/badge/containers-70-blue)
![GPUs](https://img.shields.io/badge/GPUs-RTX%205070%20Ti%20%2B%20RTX%203090-76b900)
![OS](https://img.shields.io/badge/Ubuntu-26.04-E95420)

My self-hosted infrastructure: one server running ~70 Docker containers, a second
machine for local AI, a NAS for backups. It hosts my family's smart home and voice
assistant, photos, passwords, media, my own apps, game servers, and an AI agent that
watches all of it.

It sits at my uncle's house, so it has to run itself: everything is monitored,
updated, backed up nightly, and documented well enough that an AI agent (or I, half a
year later) can work on it safely.

This repo holds the architecture, the conventions and sanitized configs, not the live
tree (that has secrets in it).

## Hardware

| machine | hardware | role |
|---|---|---|
| **max** | Intel Core Ultra 7 270K Plus, 62 GB RAM, **RTX 5070 Ti 16 GB**, 2 TB + 1 TB NVMe | the server: all containers, always-on GPU for AI |
| **p620** | Lenovo ThinkStation P620, **RTX 3090 24 GB** | AI box: 8 local LLMs behind llama-swap |
| NAS | Synology | nightly backups |
| dell | old OptiPlex 5060 (the previous server) | umbrelOS, woken by Wake-on-LAN when needed |

## Architecture

```mermaid
flowchart TB
    user((Internet)) --> cf[Cloudflare]
    cf --> router[Router :80/:443]
    router --> traefik[Traefik v3<br/>Let's Encrypt]
    subgraph max["max (Docker, one shared bridge network)"]
        traefik --> apps[Web apps & dashboards]
        traefik --> ha[Home Assistant]
        dns[Technitium DNS<br/>ad-blocking, DoT upstream]
        mon[Prometheus · Alertmanager<br/>Grafana · Uptime Kuma]
        agent[n8n AI agent]
        llm[llama.cpp on RTX 5070 Ti]
        mon -->|alerts| agent
        agent -->|allowlisted ops API| apps
    end
    lan((LAN devices)) --> dns
    ha <-->|voice| llm
    max -->|nightly backup| nas[(NAS)]
    max <-->|LLM requests| p620[p620<br/>RTX 3090, llama-swap]
```

## What runs on it

| area | services |
|---|---|
| **Edge** | Traefik v3 (automatic HTTPS), Technitium DNS (LAN resolver + ad-blocking), Cloudflare in front |
| **Smart home** | Home Assistant + my local Slovak voice assistant → **[jarvis-voice](https://github.com/ironlukas1/jarvis-voice)** |
| **AI** | llama.cpp + llama-swap on two GPUs, OmniRoute LLM gateway, SearXNG, embeddings + reranker for RAG |
| **Automation** | n8n with a Telegram AI agent, code sandbox, Playwright browser, scraping service |
| **Data** | Immich (photos, ML on the GPU), Vaultwarden (passwords), Forgejo (git), Otter Wiki, mail server |
| **Media** | Jellyfin with Intel Quick Sync transcoding, the *arr stack, qBittorrent behind a VPN container |
| **Monitoring** | Prometheus, Alertmanager, Grafana, cAdvisor, node-exporter, exportarr, Uptime Kuma |
| **My own apps** | a web desktop with VMs and live GPU streaming, [menufy](https://github.com/ironlukas1/menufy), [clothes-picker](https://github.com/ironlukas1/clothes-picker), a receipts → accounting-XML app |
| **Games** | two Minecraft servers behind mc-router: hostname routing, scale to zero after 15 idle minutes |

## Conventions

1. **One directory per service**, one `docker-compose.yml`, all web services on one
   external `homelab` network. Traefik picks them up from labels.
   → [`templates/service.compose.yml`](templates/service.compose.yml)
2. **No published ports** for web services. Docker-published ports bypass ufw, so
   anything that must stay local binds to `127.0.0.1`.
3. **Secrets only in `.env` files** (mode 600), never in compose files or git.
4. **Back up before editing** (`file.bak-<reason>`), validate (`docker compose config -q`)
   before restarting.
5. **Automatic updates with exceptions.** Watchtower updates images nightly; stateful or
   critical services (passwords, DNS, mail, n8n, game servers) opt out and get
   memory limits.
6. **One map of the machine.** An `AGENTS.md` at the root describes every host, service,
   port, schedule and rule, with a dated change log. Humans and AI agents read it first
   and update it with every change.

## Monitoring that fixes things first

[Alert rules](monitoring/prometheus/alerts.yml) cover disk space (including a
`predict_linear` "fills within 7 days" alert), memory, containers that vanish or
restart-loop, and the media apps' own health checks.

[Alertmanager](monitoring/alertmanager/alertmanager.yml) doesn't page me directly. It
sends alerts to an **AI agent in n8n** ([Big G](https://github.com/ironlukas1/big-g)) that investigates through a small,
**allowlisted ops API**: container status, logs, restarts (never of itself; Home
Assistant only at night), image cleanup, Prometheus queries, read-only views
into the media apps. It fixes what it is allowed to and messages me on Telegram only
for what it can't. A dedup step makes each warning reach it at most once a day and
each critical alert at most every two hours. If the agent itself is down, the raw
alert goes straight to my phone.

## Backups

[`scripts/nightly-backup.sh`](scripts/nightly-backup.sh) runs at 02:00:

- `pg_dump` of the photo database, WAL-safe `sqlite3 .backup` snapshots of every SQLite
  app (a plain file copy of a live SQLite database can be corrupt), 7 days kept;
- `rsync` of all configs plus `/etc` to the NAS, minus large, replaceable media;
- refuses to run if the NAS isn't mounted (rather than filling the local disk), and
  writes a `LAST_BACKUP.txt` summary next to the backup.

## Security

- SSH: keys only, no root, fail2ban (after bots made ~194k password attempts).
- Firewall default-deny; admin panels LAN-only or behind their own login + 2FA.
- Public sign-ups closed everywhere; HTTPS everywhere via Let's Encrypt.
- The AI agent never gets a shell: only the allowlisted API above, and it asks
  before anything that powers machines on or off.

## Local AI lab

- **RTX 5070 Ti (always on):** the voice assistant's brain (Qwen3.8-27B, 114 tok/s),
  Whisper speech-to-text, photo search ML, background removal, embeddings.
- **RTX 3090:** 8 models behind llama-swap (swapped on demand), multi-token-prediction
  speculative decoding, CUDA graphs, 285 W power cap, Wake-on-LAN.
- An OpenAI-compatible gateway in front of both, so apps don't care which GPU answers.
- Benchmarks behind the model choices: [jarvis-voice/docs/benchmarks.md](https://github.com/ironlukas1/jarvis-voice/blob/main/docs/benchmarks.md).

## Lessons learned

The best part of running this is what breaks. → **[docs/lessons.md](docs/lessons.md)**
(Docker vs the firewall, GPU device names that change on reboot, a database killed on
every restart, migrating a whole server with zero data loss, …)

## Repo layout

| path | what |
|---|---|
| [`infra/docker-compose.yml`](infra/docker-compose.yml) | Traefik |
| [`templates/service.compose.yml`](templates/service.compose.yml) | how every new service starts |
| [`monitoring/`](monitoring/) | alert rules and routing |
| [`scripts/nightly-backup.sh`](scripts/nightly-backup.sh) | nightly backup |
| [`docs/lessons.md`](docs/lessons.md) | incident notes |
