# Runbook: Exprsn Platform Manager (Tcl/Tk admin console)

A desktop administration console for the unified platform, modelled on IIS
Manager: a **Connections** tree on the left, a **Features View** / detail page in
the middle, and a context **Actions** pane on the right, with an **Output**
console underneath. Source: `scripts/admin-console/` (TASK-082).

```bash
npm run admin                       # launch (finds a usable wish)
npm run admin -- --root /path/to/checkout --page feat:config
npm run admin:test                  # headless unit + lifecycle tests (tcltest)
```

## Requirements

- **Tk 8.6 or newer** plus **tcllib** (for `json`). Tk 9 is recommended: it
  renders the SVG icon set natively (on 8.6 the console runs without icons).
- macOS: `brew install tcl-tk` (bundles tcllib). The system `/usr/bin/wish` is
  Tk 8.5 and is killed by current macOS on launch, so `launch.sh` skips it.
  Set `WISH=/path/to/wish` to choose a specific one.
- Debian/Ubuntu: `apt install tk tcllib`.
- `curl`, `ps`, `lsof`, `openssl` and (for Infrastructure) the `docker` CLI on `PATH`.
  The console adds `/opt/homebrew/bin` and `/usr/local/bin` itself, so a launch
  from Finder/Dock finds `node`/`npm`/`docker`.

## What it manages

| Tree node / feature | What you can do |
|---|---|
| **Server home** | Start platform (core `docker compose up -d`, then the gateway), stop gateway + workers, browse `/health` and the SPA |
| **Gateway** | Start / Stop / Restart the single HTTPS process; bindings, DB/Redis targets, CA_BASE_URL check (BUG-036/037) |
| **Modules** | All 14 modules from `src/modules/registry.js`: prefix, schema, sockets, state. Enable/disable the flag-gated ones (`PLUGINS_ENABLED`, `LOWCODE_ENABLED`, `CORTEX_ENABLED`) |
| **Workers** | Every `worker:*` alias in `package.json`: Start / Stop / Restart each or all; per-worker live log |
| **Infrastructure** | Every compose service (core + extras/optional/cortex profiles): Start / Stop / Restart, health, ports, logs |
| **Configuration Editor** | Every key in `.env.example` (schema derived automatically), grouped by section, searchable. Secrets masked with Generate; Apply writes `.env` in place |
| **Feature Flags** | All boolean settings as checkboxes |
| **Health Monitor** | Parsed `/health`: dependency probes, process/system stats, containers |
| **TLS Certificates** | Subject, SANs, expiry countdown, fingerprint; regenerate dev cert (`gen:certs`) or PKI (`pki:gen`) |
| **Database** | Connection target, schema list; run `db:bootstrap`, `db:migrate`, `db:check`, `db:backup` |
| **Logs** | Tail managed process logs (follow + filter) or `docker compose logs` |

Modules are in-process, so a module "starts" and "stops" with the gateway — just
as an IIS application lives inside its site's worker process. Flag-gated modules
are the only per-module switch, and need a gateway restart (the console offers one).

## How start / stop works

- **Start** launches the process detached (`nohup`), so it keeps running after
  the console closes. The pid goes to `.run/<id>.pid` and stdout/stderr are
  appended to `.run/logs/<id>.log` (`.run/` is gitignored).
- The **gateway** counts as *Running* once its `HTTPS_PORT` has a listener;
  until then it is *Starting*, and the console polls `/health` for up to 120s
  and reports when it answers (or shows the log tail if it dies on boot).
- In development the gateway is started with `NODE_TLS_REJECT_UNAUTHORIZED=0`
  so the in-process CA loopback accepts the self-signed edge cert. This is a
  toggle (Action menu / Gateway page) and is never applied when
  `NODE_ENV=production`.
- **Stop** sends SIGTERM to the process and its direct children (e.g. ffmpeg
  under `worker:live`) and waits 15s; if it is still alive you are asked before
  a SIGKILL.
- **External processes** (`npm start` in a terminal, nodemon, another session)
  are detected: the gateway by its listening port, a worker by its script path
  and working directory. They show as *Running — external*; Stop asks first and
  Restart replaces them with a console-managed instance.

## Configuration edits

- Apply validates first (booleans, ports, ≥32-char secrets, no `DEV_BYPASS`
  with `NODE_ENV=production`), then writes **only the changed keys** in place —
  comments and ordering are preserved, duplicates collapsed, new keys appended
  under a dated marker. A backup `.env.bak-YYYYmmdd-HHMMSS` is taken first and
  the file is written `0600`.
- `CORTEX_ASYNC_ROLE` is refused (the gateway won't boot with it in `.env`).
- Keys in `.env` that `.env.example` doesn't document appear in an
  "Undocumented (.env only)" section.
- `scripts/setup-tui.js` (`npm run setup`) is still the guided first-run flow;
  this console is the day-2 editor.

## Troubleshooting

- **Infrastructure says "Docker daemon not responding".** Docker Desktop has
  hung or stopped. Every Docker call has a 10–15s timeout, so the console stays
  responsive; reopen Docker Desktop (Infrastructure ▸ Open Docker Desktop) and it
  recovers on the next poll.
- **Gateway goes Starting → Stopped.** It exited during boot — the console logs
  the last lines; open Logs ▸ gateway. Usual causes: Postgres/Redis not up
  (start core services first), or `CA_BASE_URL` not pointing at
  `https://localhost:<HTTPS_PORT>/ca`.
- **No window on macOS.** You are probably running `/usr/bin/wish` (Tk 8.5).
  Use `npm run admin` or `/opt/homebrew/bin/wish`.
- **Status polling** reads `ps`/`lsof` every 4s and Docker every ~12s. It never
  calls authenticated endpoints (fast polling of those trips the shared CA
  validate rate limit). `/health` is only fetched on the Health page, every 15s.
