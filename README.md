# OpenClaw Watchdog 🐕

Lightweight gateway health monitor + auto-recovery for [OpenClaw](https://github.com/openclaw/openclaw).

## Features

- **Health checks** every 5 min (process + `/health` endpoint + response time)
- **Memory leak detection** (50MB+ growth in 10 min → alert)
- **3-tier auto-recovery**: graceful restart → launchctl kickstart → clear jiti cache + start
- **Feishu notifications** with quiet hours (23:00–08:00)
- **Recovery log** → `memory/recovery-log.md` (agent can learn from past incidents)
- **30-min cooldown** between recovery incidents
- Pure bash, zero dependencies beyond OpenClaw + curl + python3

## Install

```bash
git clone https://github.com/heyloo-cheng/openclaw-watchdog.git
cd openclaw-watchdog
./install-watchdog.sh
```

## Config

Edit `~/.openclaw/watchdog/openclaw-watchdog.sh`:

| Variable | Default | Description |
|----------|---------|-------------|
| `CHECK_INTERVAL` | 300 | Check interval (seconds) |
| `MAX_FAILURES` | 2 | Consecutive failures before recovery |
| `MAX_RESTARTS` | 3 | Max restart attempts per incident |
| `MEMORY_WARNING_MB` | 600 | Memory warning threshold |
| `MEMORY_CRITICAL_MB` | 800 | Memory critical threshold |
| `MEMORY_LEAK_MB` | 50 | Leak detection (MB/10min) |
| `QUIET_START/END` | 23/8 | Quiet hours |

## Uninstall

```bash
launchctl unload ~/Library/LaunchAgents/ai.openclaw.watchdog.plist
rm ~/Library/LaunchAgents/ai.openclaw.watchdog.plist ~/.openclaw/watchdog/openclaw-watchdog.sh
```

## License

MIT
