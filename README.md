# imbytecat/homebrew-tap

Personal Homebrew tap for Chinese-vendor desktop apps. Some vendors gate
downloads behind sticky per-IP CAPTCHAs — a small Cloudflare Worker in
[`worker/`](worker/) resolves those from edge IPs so `brew install` works
from any home network. Other casks point at the vendor CDN directly.

## Install

```sh
brew tap imbytecat/tap
brew trust --cask imbytecat/tap/<cask>
brew install --cask imbytecat/tap/<cask>
```

## Casks

| Cask | Notes |
| --- | --- |
| [`roxy-browser`](Casks/roxy-browser.rb) | RoxyBrowser (Roxy浏览器). Apple Silicon only, `.pkg` installer with vendor postinstall script that POSTs an install-completion event to `*.gate.roxybrowser.cn/.net`. |
| [`ugreen-nas`](Casks/ugreen-nas.rb) | UGREEN NAS (绿联云). |

## How it works

CAPTCHA-gated casks (e.g. `ugreen-nas`) point `url` at the Worker:

```
brew install ──▶ Cask url (workers.dev/<vendor>/dl?…)
                   │
                   ▼
              Cloudflare Worker  ──▶  vendor LIST/SIGN API  ──▶  signed CDN URL
                   │                                                  │
                   └────────── 302 redirect ─────────────────────────┘
```

Casks whose vendor CDN is publicly reachable (e.g. `roxy-browser`) point
`url` straight at the CDN and skip the Worker.

- Cask pins `version` + `sha256` of the published build; its `livecheck`
  block reads the vendor's version source (LIST endpoint, version JSON, or
  `-latest` redirect — no CAPTCHA).
- A daily GitHub Action runs `brew livecheck` over the tap and, for each
  outdated cask, `brew bump-cask-pr --write-only` (downloads the new build,
  rewrites `version` + `sha256`, runs `brew audit --online` + `brew style`),
  then commits straight to `main`. No per-cask scripts.
- The Worker caches each signed URL for 2 min (Cloudflare `caches.default`)
  so hot installs share a single upstream call.

See [`worker/README.md`](worker/README.md) for Worker deploy steps and
[`AGENTS.md`](AGENTS.md) for how to add a new cask.

## Development

```sh
mise install               # node + pnpm + just + actionlint + shellcheck (mise.toml)
just                       # list recipes
just bump ugreen-nas       # run the bump workflow on GitHub for one cask
just style                 # actionlint + shellcheck on workflows
just worker-test           # pnpm install + typecheck + vitest
```
