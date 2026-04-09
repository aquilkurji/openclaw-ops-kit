# ⚙️ OpenClaw Ops Kit

> **Production-grade automation for [OpenClaw](https://github.com/openclaw/openclaw).**
> Keep your AI agents alive, monitored, and self-healing.

Your agents are only as reliable as the infrastructure running them. This kit provides the watchdogs, backups, health checks, and monitoring that keep everything humming — without burning LLM tokens on ops.

---

## 🏗️ Architecture

```
┌─────────────────────────────────────────────┐
│  MISSION LAYER (Agents + Heartbeats)        │
├─────────────────────────────────────────────┤
│  COMMAND LAYER (No-LLM Health Checks)       │  ← command-layer.sh
├─────────────────────────────────────────────┤
│  WATCHDOG CASCADE                           │  ← 3-tier monitoring
│  ┌──────────┐ ┌──────────┐ ┌──────────────┐│
│  │ watchdog  │ │heartbeat │ │  external    ││
│  │  (10min)  │ │ watchdog │ │  watchdog    ││
│  │           │ │  (10min) │ │  (5min)      ││
│  └──────────┘ └──────────┘ └──────────────┘│
├─────────────────────────────────────────────┤
│  INFRASTRUCTURE                             │
│  backup · sentinel · dashboard · gateway    │
└─────────────────────────────────────────────┘
```

---

## 📦 What's Inside

### Scripts (`scripts/`)

| Script | Purpose | LLM? |
|--------|---------|------|
| **`command-layer.sh`** | Core health checks every 15min — gateway alive, disk space, network, cron health | ❌ No |
| **`watchdog.sh`** | Monitors gateway process, restarts if dead, checks WiFi/network | ❌ No |
| **`heartbeat-watchdog.sh`** | Ensures agent heartbeats are firing on schedule | ❌ No |
| **`external-watchdog.sh`** | Checks external connectivity + API endpoints | ❌ No |
| **`backup.sh`** | Daily encrypted backup of OpenClaw config, sessions, workspace | ❌ No |
| **`restore.sh`** | Restore from backup with integrity verification | ❌ No |
| **`api-health-check.sh`** | Tests 17 API endpoints (Anthropic, OpenRouter, GitHub, etc.) | ❌ No |
| **`capability-radar.py`** | Scans GitHub, HuggingFace, ClawHub, HN for new tools/skills | ✅ Yes |
| **`context-sentinel.sh`** | Monitors agent context usage, alerts before compaction | ❌ No |
| **`cost-watchdog.sh`** | Tracks API spend, alerts on anomalies | ❌ No |
| **`dashboard_data.sh`** | Collects system metrics for the dashboard | ❌ No |
| **`health.sh`** | Quick system health summary | ❌ No |
| **`disify.sh`** | Checks if an email address is disposable/temporary | ❌ No |
| **`work-continuator.sh`** | Resumes interrupted agent work after crashes | ❌ No |

### LaunchAgents (`launchagents/`)

macOS LaunchAgent plists for persistent background services:

| Agent | Interval | What It Does |
|-------|----------|-------------|
| `gateway` | on-demand | OpenClaw gateway process |
| `node` | on-demand | OpenClaw node companion |
| `command-layer` | 15 min | No-LLM health checks |
| `watchdog` | 10 min | Gateway process monitor |
| `heartbeat-watchdog` | 10 min | Agent heartbeat monitor |
| `external-watchdog` | 5 min | External connectivity |
| `sentinel` | 5 min | Security monitoring |
| `backup` | daily 3 AM | Automated backups |
| `dashboard` | on-demand | Dashboard web server |
| `dashboard-refresh` | 10 sec | Dashboard data refresh |
| `work-continuator` | on-demand | Resume interrupted work |

---

## 🚀 Installation

```bash
# Clone
git clone https://github.com/aquilkurji/openclaw-ops-kit.git
cd openclaw-ops-kit

# Copy scripts
cp scripts/* ~/.openclaw/scripts/
chmod +x ~/.openclaw/scripts/*.sh

# Install LaunchAgents (macOS)
cp launchagents/*.plist ~/Library/LaunchAgents/

# Edit plists to update paths to your user directory
sed -i '' "s|\$HOME|$HOME|g" ~/Library/LaunchAgents/ai.openclaw.*.plist

# Load agents
for plist in ~/Library/LaunchAgents/ai.openclaw.*.plist; do
  launchctl load "$plist"
done
```

---

## 🔑 Design Principles

1. **No-LLM by default.** Health checks don't burn tokens. The command layer runs pure bash.
2. **Cascade monitoring.** Three independent watchdogs — if one fails, the others catch it.
3. **Fail loud.** Every failure generates an alert, not a silent log entry.
4. **Self-healing.** Gateway crashes → auto-restart. Network drops → auto-reconnect.
5. **Backup everything.** Daily backups with integrity verification. Restore tested.

---

## 📄 License

MIT

---

*Built by [@aquilkurji](https://github.com/aquilkurji) and Sherlock 🔍 — keeping AI agents alive since 2026.*
