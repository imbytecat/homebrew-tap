# homebrew-proxy

Cloudflare Worker that resolves vendor signed-URL APIs and 302-redirects to
the real download. Used by CAPTCHA-gated casks in
[`imbytecat/homebrew-tap`](..) so end-user installs don't hit per-IP
CAPTCHAs on vendor APIs.

## Stack

- TypeScript on Workers runtime, [Hono](https://hono.dev) for routing
- Wrangler + vitest pinned in `package.json` + `pnpm-lock.yaml` (CI runs `pnpm install --frozen-lockfile`)
- [`redirectProxy`](src/lib/proxy.ts) — vendor modules supply one or more resolver functions (by version, by pinned artifact id, etc.) + cache key + TTL

## Routes

| Route | Vendor | Notes |
| --- | --- | --- |
| `GET /ugnas/dl?v=<version>&id=<id>` | UGREEN | When `id` is supplied (current `Casks/ugreen-nas.rb`), Worker calls the vendor's by-id TEMP_LINK endpoint directly — no LIST round-trip. When `id` is missing (legacy / not-yet-rebumped caller), Worker falls back to LIST + version match for backward compat. Signed URL cached 120 s per `id` (or per `v` on the fallback path). |

## Local dev

```sh
mise install                       # from repo root: node + pnpm + just
just worker-dev                    # pnpm install + wrangler dev at http://localhost:8787
just worker-test                   # pnpm install + tsc --noEmit + vitest
```

## First-time deploy

```sh
cd worker
pnpm install
pnpm exec wrangler login           # browser-based OAuth
pnpm run deploy
```

Wrangler assigns `https://homebrew-proxy.<your-subdomain>.workers.dev`. If
your CF subdomain isn't `imbytecat`, update each proxied cask's `url`.

## Auto-deploy from CI

```sh
gh secret set CLOUDFLARE_API_TOKEN
```

Token from Cloudflare Dashboard → My Profile → API Tokens → *Edit Cloudflare
Workers* template. `.github/workflows/worker.yml` runs typecheck + vitest on
every PR/push touching `worker/**`, `mise.toml`, or the workflow, then
`pnpm run deploy` on pushes to `main`.

## Cache

Each signed URL is cached 120 s in `caches.default` (UGREEN signatures live
~8 min, so even slow installs finish before expiry). Hot keys share one
upstream call so end users almost never trigger upstream CAPTCHA even at
Worker level.
