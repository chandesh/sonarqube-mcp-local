# Local SonarQube + MCP server

A Docker Compose stack that runs SonarQube Community Build and the official
[SonarQube MCP server](https://github.com/SonarSource/sonarqube-mcp-server), so an agentic CLI
(OpenCode first) can query issues, security findings, measures and quality gates of local projects.

| Service | Image | Address |
| --- | --- | --- |
| SonarQube | `sonarqube:26.12.0.136340-community` | http://127.0.0.1:2500 |
| MCP server (Streamable HTTP) | `sonarsource/sonarqube-mcp:1.34.0.5518` | http://127.0.0.1:2501/mcp |
| PostgreSQL | `postgres:17` | port 2502 inside the compose network only |

Everything binds to `127.0.0.1`. PostgreSQL is not published to the host. There is no TLS; do not
expose these ports beyond this machine. Telemetry to SonarSource is off for both SonarQube and the
MCP server.

## Requirements

- Docker Desktop, running. SonarQube uses about 2 GB of memory and the MCP server about 0.7 GB
  (its Java heap is capped at 512 MB with `JAVA_OPTS`). A 4 GB Docker VM works, but a scan then takes
  about three minutes and leaves little headroom for other containers. 6 GB or more is better.
- `make`, `bash`, `curl`, `python3`, `openssl` (all present on macOS).

## Quick start

```sh
make start     # start everything, create credentials in .env
make demo      # scan the bundled sample (a few minutes)
make verify    # prove SonarQube, the MCP server and the findings end to end
make opencode  # add the MCP server to ~/.config/opencode/opencode.json
```

Then give OpenCode the token (next section).

`make start` is safe to repeat: it reuses the existing passwords, user, project and token.

### The `vm.max_map_count` prompt

SonarQube's embedded search needs `vm.max_map_count >= 524288` in the Docker VM; Docker Desktop
ships a lower value. `make start` checks it and does nothing when it is already high enough. Otherwise
it explains and asks before running a privileged helper container (`--privileged --pid=host`) that
raises the value. It never lowers it. The setting is lost when Docker Desktop restarts, so the next
`make start` asks again. Answering no stops `make start` before anything is started.

## Give OpenCode the token

`make opencode` adds this entry under `mcp.servers` in your global OpenCode config. It makes a
timestamped backup first, keeps your comments and other entries, does nothing if the entry already
exists, and refuses to write if it cannot find `mcp.servers`.

```jsonc
"sonarqube": {
  "type": "remote",
  "url": "http://127.0.0.1:2501/mcp",
  "headers": { "Authorization": "Bearer {env:SONARQUBE_TOKEN}" },
  "oauth": false
}
```

The config holds no secret. OpenCode reads the token from the `SONARQUBE_TOKEN` environment
variable of its **background service**, which is a separate process from your terminal:

1. `make token-env` prints an `export SONARQUBE_TOKEN=$(...)` line. Paste it into your shell. It
   reads the token from `.env` when it runs, so the token itself is never printed. Add the line to
   `~/.zshrc` to keep it across terminals.
2. From that shell, run `opencode service restart` while no session is in the middle of a task.
3. `opencode mcp list` should show `sonarqube  connected`.

If it shows `needs authentication`, the service does not have the token, usually because it was
started from somewhere without it (another terminal, the desktop app). Open a terminal where
`echo ${SONARQUBE_TOKEN:+set}` prints `set` and run `opencode service restart` there.

`opencode service set env` can also set the variable, but it takes the value as a command argument
and stores it in OpenCode's service config, and the stored copy goes stale after every rotation.
These scripts avoid both, so the steps above don't use it.

Repeat these steps after every `make generate-token`.

## Commands

| Command | What it does |
| --- | --- |
| `make help` | List every command. |
| `make start` | Start the stack and provision credentials. Returns the MCP server to read-only. |
| `make stop` | Stop the containers. Data and `.env` are kept. |
| `make restart` | `stop` then `start`. Data is kept. |
| `make reset` | Delete all data and `.env`. Asks first; only `y` proceeds. |
| `make status` | Container state and versions. |
| `make logs SERVICE=mcp` | Follow logs (`mcp`, `sonarqube` or `db`; all when omitted). |
| `make open` | Open SonarQube in the browser. |
| `make demo` | Scan `sample/` into the demo project. |
| `make scan DIR=/path [KEY=..] [NAME=..]` | Scan any directory. |
| `make verify` | End-to-end check. Fails if the demo has no issue or no security finding, or was never scanned. |
| `make generate-token` | Rotate the agent token. |
| `make token-env` | Print the command that exports the token. |
| `make opencode` | Add the MCP server to the global OpenCode config. |
| `make test` | Static and live checks of this repository. |

## Users and permissions

| User | Used for | Permissions |
| --- | --- | --- |
| `admin` | Provisioning only (`make start`, creating projects in `make scan`). | Administrator. |
| `mcp-agent` | The MCP server and the scanner. | Execute Analysis (global) and Browse on each provisioned project. Nothing else. |

Both passwords are generated (28 characters: upper, lower, digit, special) and stored in `.env`.
The default `admin`/`admin` login stops working after the first `make start`.

To make `mcp-agent` genuinely limited, `make start` also changes three instance-wide defaults, because
every SonarQube user belongs to the `sonar-users` group:

- `sonar-users` loses Create Projects.
- In the default permission template, Browse, See Source Code, Administer Issues and Administer
  Security Hotspots move from `sonar-users` to `sonar-administrators`.
- New projects are private.

Any other non-admin user you create therefore sees no project until you grant access.

## Scanning your own code

```sh
make scan DIR=$HOME/work/code/my-app
```

- The directory is mounted read-only; scanner scratch files stay inside the container.
- If the directory has a `sonar-project.properties`, its key, name and sources are used as they
  are. Otherwise the key is the directory name. Only the server URL and token are always set here.
- `admin` creates the project (private) and grants Browse to `mcp-agent`; the scan runs as
  `mcp-agent`.

## Read-only by default

The MCP server starts with `SONARQUBE_READ_ONLY=true`: tools that change issue or hotspot status are
not offered (12 tools). To offer them (14 tools):

```sh
SONARQUBE_READ_ONLY=false make start
```

A plain `make start` returns to read-only. `make generate-token` keeps whichever mode is running.
`make verify` checks that the tools offered match the running mode.

Offering the write tools is not enough to use them: `mcp-agent` has no Administer Issues or
Administer Security Hotspots permission, so SonarQube rejects the change until you grant those on
the project (Project Settings > Permissions). That path has not been exercised here.

## Rotating the token

`make generate-token` creates a new token, restarts the MCP server with it, checks the connection
(SonarQube, the MCP handshake, the agent's project list and snippet analysis; no scan is needed),
and only then revokes the old one. If verification fails, the previous token is put back and the new
one is revoked.

Only tokens of `mcp-agent` whose name starts with `opencode-mcp-` are ever revoked. Other tokens,
and other users' tokens, are left alone.

A `SONARQUBE_TOKEN` exported in your shell never reaches the MCP container: the scripts always pass
the value from `.env`. OpenCode keeps using the old token until you repeat the steps in
"Give OpenCode the token".

## Secrets

- `.env` holds both passwords and the token. It is git-ignored and mode `600`.
- The scripts pass credentials to `curl` through a config on stdin and to the scanner through the
  `SONAR_TOKEN` environment variable, never as command arguments, and never print them.
- `make token-env` prints a command, not the token.

## What Community Build cannot do

- No branch or pull-request analysis: the `branch` and `pullRequest` tool parameters do not work.
- No taint analysis (the engine behind most SQL injection and XSS findings) and no dependency
  risks. The demo therefore uses findings this edition does report: weak hashing (`python:S4790`),
  disabled certificate validation (`python:S4830`) and disabled hostname verification
  (`python:S5527`).
- On this version those are reported as security *issues*; the older "security hotspots" API is
  deprecated and returns none for the demo.

Because the MCP server runs as a network service, it cannot read your files. The
`analyze_code_snippet` tool needs the file content passed in, and upstream has marked that tool as
deprecated.

## Upgrading

Image tags are pinned in `docker-compose.yml` (and asserted in `tests/check-compose.sh`). Change
both, then `make start`. SonarQube migrates its database on start; there is no downgrade, so back up
the `sonarqube-mcp_postgresql` volume first if the data matters.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `make start` stops with "did not reach UP" | `make logs SERVICE=sonarqube`. Usually memory, or `vm.max_map_count` after a Docker Desktop restart. |
| SonarQube stops during or right after a scan | Out of memory: `docker inspect --format '{{.State.OOMKilled}}' sonarqube-mcp-sonarqube-1` prints `true`. Give Docker Desktop more memory or stop other containers, then `make start`. |
| "Could not authenticate as admin" | The admin password was changed outside these scripts. Put the current one in `.env` as `SONAR_ADMIN_PASSWORD` and rerun. |
| "MCP did not become healthy" | `make logs SERVICE=mcp`; `curl http://127.0.0.1:2501/health`. |
| OpenCode shows `needs authentication` | The OpenCode service lacks `SONARQUBE_TOKEN`, or holds a rotated one. |
| `make verify` reports no analysis | Run `make demo` first. |

## Tests

`make test` runs the compose, hygiene, sysctl (against a fake `docker`), OpenCode-config (against a
fixture), credential, MCP and secret-leak checks. Two more are run by hand because they disturb the
running stack:

- `bash tests/check-rotate.sh` rotates the token several times.
- `bash tests/check-teardown.sh` stops and restarts the stack.

## Other MCP clients

Any client that speaks Streamable HTTP can use the same server: URL `http://127.0.0.1:2501/mcp`,
header `Authorization: Bearer <token>`. Only OpenCode is set up and tested here.
