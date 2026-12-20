# AGENTS.md

Operational notes for AI coding agents working in `imbytecat/homebrew-tap`.

`README.md` is the human-facing front page. Anything dev-only belongs here.

## Architecture in one paragraph

This tap distributes Chinese NAS clients and similar desktop software whose
vendor download endpoints sometimes sit behind sticky per-IP CAPTCHAs. To
make `brew install` work from any user's home network, **CAPTCHA-gated**
casks point their `url` at a Cloudflare Worker (`worker/`, name
`homebrew-proxy`); the Worker hits the vendor API from Cloudflare edge IPs
and 302-redirects to the freshly-signed CDN URL. Casks with **publicly
reachable CDN URLs** (e.g. `roxy-browser`) skip the Worker entirely and
point `url` at the vendor CDN directly. The cask always pins `sha256` of
the published build. Updates are stock Homebrew: each cask's `livecheck`
block is its version source, and `bump.yml` runs `brew livecheck` +
`brew bump-cask-pr` daily and commits straight to `main`. There are no
per-cask scripts; a code change is only needed when upstream really breaks
(URL scheme, artifact format, version source). **Do not write a
CAPTCHA-gated cask whose URL points directly at the vendor API — that route
has been tried and it fails in production due to CAPTCHA.**

## Layout

|Path|Owns|
|---|---|
|`Casks/<name>.rb`|The cask. Pure declarative DSL. No `require`, no custom class, URL must include `#{version}` interpolation, `livecheck` block required — it is what `bump.yml` bumps from.|
|`worker/`|Cloudflare Worker. TS + Hono. Each new vendor = a Hono sub-app under `worker/src/vendors/<vendor>.ts`, mounted in `worker/src/index.ts`. The generic `redirectProxy(c, { resolve, cacheKey, ttl })` helper in `worker/src/lib/proxy.ts` handles `caches.default` + 302; vendor modules export one or more resolver functions (by version, by pinned artifact id, etc.) and a `Hono` sub-app whose route picks the right resolver based on query params. `USER_AGENT` is the one shared constant.|
|`worker/src/vendors/*.test.ts`|Vitest tests for each vendor's resolver. Plain node env, `fetch` mocked via `vi.spyOn`. Pool-Workers is not used — we only test pure resolve logic, not `caches.default`.|
|`worker/pnpm-workspace.yaml`|pnpm settings only: `allowBuilds` approves the `esbuild` + `workerd` postinstalls. pnpm 12 fails `pnpm install` on unapproved build scripts (`ERR_PNPM_IGNORED_BUILDS`).|
|`worker/wrangler.toml`|Pins `name = "homebrew-proxy"`, `main = "src/index.ts"`, `compatibility_date = "<recent>"`. Bump `compatibility_date` rather than dropping it.|
|`.github/workflows/ci.yml`|macOS: `brew style --cask imbytecat/tap` + offline `brew audit --cask --tap imbytecat/tap`. Push to `main` / PR touching `Casks/**` or `.github/workflows/**`.|
|`.github/workflows/worker.yml`|ubuntu + `jdx/mise-action` (node + pnpm from `mise.toml`): `pnpm install --frozen-lockfile` → `typecheck` → `test` on PR/push touching `worker/**`, `mise.toml`, or the workflow; then `pnpm run deploy` on push/dispatch on `main`.|
|`.github/workflows/bump.yml`|Daily (06:17 UTC, off-the-hour) + manual (`cask` input bumps one). `livecheck` job (ubuntu) → `bump` job (macOS, only when something is outdated) → one commit per cask on the triggering branch. See "Bump flow".|
|`.github/dependabot.yml`|Daily grouped updates for `github-actions`; weekly grouped for worker deps (the `npm` ecosystem covers pnpm).|
|`mise.toml`|The toolchain: node, pnpm, just, actionlint, shellcheck, major-pinned. Nothing else manages tools (no nix, no direnv).|
|`Justfile`|`set shell := ["bash", "-ceuo", "pipefail"]`. Recipes: `bump <name>` (dispatches `bump.yml` via `gh`) / `style` (actionlint + shellcheck) / `worker-test` (typecheck + vitest) / `worker-dev` / `worker-deploy`. Worker recipes run `pnpm install --frozen-lockfile` first.|

## Cask invariants (the cop will catch you)

- **`url` must interpolate `version` literally in source**. Audit's
  `unversioned?` check (`brew/Library/Homebrew/cask/url.rb`) grep's the
  source line for `#{` — if absent it forces `sha256 :no_check`.
- **`livecheck` must emit exactly the cask's `version` string.** `bump.yml`
  hands livecheck's `latest` verbatim to `brew bump-cask-pr --version`, and
  `brew audit --online` fails when the two differ. When the `url` needs more
  than the marketing version (build number, vendor artifact id), use the
  comma-separated `version "<marketing>,<extra>"` convention,
  `#{version.csv.first}` / `#{version.csv.second}` in `url`, and a livecheck
  block returning `"#{version},#{extra}"` (canonical upstream examples:
  `roblox`, `neteasemusic`, `lm-studio`). `ugreen-nas` does this for the
  vendor artifact id.
- **Omit `verified:` from `url`**. Homebrew deprecated this parameter;
  use default URL verification, including for Worker and third-party CDN URLs.
- **`zap trash:` array is sorted case-insensitively** by the
  `Cask/ArrayAlphabetization` cop (`a.downcase <=> b.downcase`). ASCII
  sort (`U` < `c`) is wrong; `downcase` (`u` > `c`) is right.
- **`uninstall` keys follow a fixed order** enforced by
  `Cask/UninstallMethodsOrder`: `quit` before `pkgutil` before
  `delete`/`trash`. Alphabetical or "convenient" ordering fails.
- **`depends_on macos:` uses a supported symbol**, e.g. `:monterey`,
  not a comparison string. Use `depends_on :macos` when the vendor's
  minimum is at or below Homebrew's oldest allowed macOS version.
  Sort `depends_on` stanzas by key: `arch` before `macos`.
- **Don't write Ruby logic in the cask** beyond the `livecheck` strategy
  block. Custom `using:` classes and inline `require` statements have zero
  precedent in `homebrew/homebrew-cask` and we ripped them out. Keep it
  declarative.

## Comments

- Cask files: none.
- Workflows / TypeScript: none beyond what's needed to disambiguate
  non-obvious behavior.

When adding any new comment, justify it as documenting non-obvious
*external* behavior or a public-API contract — never restating code. The
session hook will object otherwise.

## Bump flow

- `livecheck` job (ubuntu) runs `brew livecheck --cask --json` over the tap
  (or the one dispatched cask) and hands `[{cask, version}]` of outdated
  casks to `bump`. A macOS runner is only booked when something is
  outdated: hosted macOS arm64 runners are capacity-constrained, and
  daily macOS jobs that only discovered "nothing to do" were regularly
  cancelled with "The job was not acquired by Runner".
- A livecheck error (vendor API down, version source changed) fails the
  run, but only after the outdated list is published — `bump` runs on
  `!cancelled()` — so one broken vendor never blocks the others. JSON mode
  reports "Unable to get versions" as an `error` entry with exit status 0,
  so the job checks the JSON as well as the exit status.
- `bump` job (macOS) runs `brew bump-cask-pr --write-only --version
  <latest>` per outdated cask: it downloads the new artifact (through the
  Worker for proxied casks), rewrites `version` + `sha256`, then runs
  `brew audit --cask --online --fix` (download, livecheck version, signing,
  `min_os` — which `--fix` corrects in `depends_on macos:`) and
  `brew style --fix`; on failure it restores the file and exits non-zero.
  Each success becomes one commit `chore(<cask>): 自动 bump 至 <version>`;
  the job rebases onto the branch tip, pushes, then fails if any cask
  failed. macOS is required: the signing and `min_os` audits need macOS
  tools to inspect DMGs/pkgs.
- Commits land on `main` directly, no PR. PRs opened with
  `${{ github.token }}` get their `ci.yml` run parked as `action_required`
  and recorded as `failure` once merged, and waiting for a manual merge
  leaves a stale UGREEN cask uninstallable (see Worker). Pushes made with
  `${{ github.token }}` trigger no workflows, so `bump-cask-pr`'s inline
  audit + style are the gate.
- **`header_match` needs a redirect chain that ends in 2xx.** When the last
  hop answers 4xx to both HEAD and GET, Homebrew's `curl_headers` raises
  and `page_headers` drops every header — the first hop's `Location`
  included — so livecheck reports "Unable to get versions"
  ([headers.rb](https://github.com/Homebrew/brew/blob/main/Library/Homebrew/utils/curl/headers.rb)).
  `roxy-browser`'s `-latest` redirect ends at an Aliyun OSS bucket that
  answers 403 to anonymous requests, so its livecheck reads the version
  JSON the vendor's download page uses instead.
- The cask `url` keeps whatever CDN serves the files; livecheck and
  `bump-cask-pr` never look at the download host. `roxy-browser` stays on
  Vultr, which keeps serving every build. Only touch the `url` when it
  stops serving new versions — `bump-cask-pr`'s download then fails and
  the run goes red.
- `concurrency: bump-${{ github.ref }}` serializes schedule + manual runs on
  one branch; a manual dispatch on a feature branch pushes bump commits to
  that branch, not `main`.
- Manual bump: `just bump <cask>` (= `gh workflow run bump.yml -f
  cask=<cask>`). Running `brew bump-cask-pr` locally needs a writable tap
  clone under `$(brew --repository)/Library/Taps`.

## Worker

- Pinned versions live in `worker/package.json` + `worker/pnpm-lock.yaml`.
  CI installs with `pnpm install --frozen-lockfile` and deploys with the
  package-local wrangler via `pnpm run deploy`. **Never `pnpm deploy`** —
  that is pnpm's built-in workspace-deploy command, not the script.
  mise provides node + pnpm only; wrangler / vitest live in
  `worker/node_modules/` (the `just worker-*` recipes install them).
- `caches.default` (Cloudflare Cache API) is used instead of KV — no
  bindings to manage. TTL is 120 s for UGREEN — well under the observed
  ~8 min signature lifetime, so a cached signed URL is unlikely to expire
  mid-install. Tighter than the previous 5 min to leave more headroom for
  retries and slow connections.
- Public Worker has no auth — cask URLs need to be hit by any user's brew.
  Abuse model: external attacker can fan-out vendor LIST/SIGN calls from
  CF edge. Mitigation lives in the Cloudflare dashboard, not in code:
  enable per-IP rate limiting on `/ugnas/*` (and any future vendor route)
  via WAF if traffic spikes. Don't add request auth.
- The Worker URL hostname (`homebrew-proxy.imbytecat.workers.dev`) is
  hardcoded in each proxied cask's `url` (cask DSL can't share constants).
- Worker-proxied casks pin the **vendor artifact id** in the cask URL when
  the upstream LIST API only exposes the current version: composite
  `version "<version>,<id>"`, `?v=#{version.csv.first}&id=#{version.csv.second}`,
  livecheck returns `"<version>,<id>"`. The Worker then hits the vendor's
  by-id endpoint and skips LIST. UGREEN only signs the current build:
  superseded ids return empty `data` and the Worker 502s, so a stale cask
  is uninstallable until the next daily bump lands.
- TypeScript strict + `@cloudflare/workers-types`. `pnpm run typecheck`
  must pass. `pnpm exec wrangler deploy --dry-run` works offline as a smoke
  test.
- `pnpm test` runs vitest in plain node env, mocking `globalThis.fetch`.
  Tests only cover the vendor resolver functions (`resolveById`,
  `resolveByVersion`, etc.) and early-return Hono validation paths;
  the `redirectProxy` cache layer is Cloudflare-runtime-only and not
  exercised in tests.

## CI workflow gotchas

- **`Homebrew/actions/setup-homebrew@main` turns the checkout into the tap**
  when `$GITHUB_REPOSITORY` matches `^.+/homebrew-.+$`: it wipes
  `GITHUB_WORKSPACE` (`.git` included), symlinks
  `$(brew --repository)/Library/Taps/imbytecat/homebrew-tap` to it, and
  re-checks out `GITHUB_SHA` on a local branch named after the default
  branch. `actions/checkout`'s `ref:` and persisted credentials don't
  survive, and edits made before it are lost — run it before anything
  writes to the tree. That's why `bump` passes `token: ${{ github.token }}`
  to setup-homebrew (a global `http.extraheader`) for its `git push`.
  ([main.sh](https://github.com/Homebrew/actions/blob/main/setup-homebrew/main.sh))
- Address casks by **tap-qualified token** (`imbytecat/tap/<cask>`), not a
  file path — Homebrew rejects cask files outside `HOMEBREW_LIBRARY/Taps/`,
  and the file-path form resolves to the workspace.
- `brew audit --tap imbytecat/tap` is the canonical tap-wide form used by
  `homebrew/homebrew-cask` itself. Don't enumerate casks manually.
- `brew style` does **not** accept `--tap`; pass the tap name as a
  positional (`brew style --cask imbytecat/tap`). Only `brew audit` has
  `--tap`. (One of those gotchas you only find by failing CI.)
- `brew audit` runs without `--new` here. `--new` is for casks being
  submitted to `homebrew/homebrew-cask` and applies strict rules
  irrelevant to a personal tap.
- **`ci.yml` audits offline.** `--online` (download + sha256, livecheck
  version match, signing, `min_os`) belongs to `bump-cask-pr` inside
  `bump.yml`. Tap-wide online audits on every PR/push went red whenever
  upstream shipped before the bump landed ("Version 'X' differs from 'Y'
  retrieved by livecheck") and whenever UGREEN's superseded id 502'd —
  noise on unrelated PRs, dependabot's included.
- `ci.yml` and `worker.yml` are path-filtered, so worker-only PRs
  (dependabot) never book a macOS runner and cask-only pushes don't run
  vitest.
- The deploy job explicitly fails with a clear error when
  `CLOUDFLARE_API_TOKEN` is missing — don't remove that check, the
  underlying `wrangler` failure is unreadable.

## `brew style` internals (the part nobody tells you)

`brew style` is **four linters orchestrated by one command**, not just rubocop:

|Tool|Targets|Installed by `brew style`|
|---|---|---|
|`rubocop`|`*.rb` (casks)|via `Library/Homebrew/style.rb`|
|`shellcheck`|`*.sh` (we have none) and **embedded in actionlint**|brew formula|
|`shfmt`|`*.sh`|brew formula|
|`actionlint`|`.github/workflows/*.yml`|brew formula|

Key implications:

- **Homebrew's rubocop config applies to every `*.rb` in the tap** and
  Homebrew keeps adding cops (`Homebrew/SimpleInterpolation`,
  `Homebrew/SingleUseMethod`, …). Any Ruby outside `Casks/` turns each
  Homebrew release into a potential red CI — one reason the tap has none.
- **`brew style` has no flag to disable actionlint** (only `--only-cops` /
  `--except-cops` exist, and those are rubocop-only). If you ever need to
  suppress an actionlint check, use `.github/actionlint.yaml`'s
  `paths.ignore` or inline `# actionlint-disable` directives.
- **Local `actionlint` ≠ `brew style`'s actionlint.** Standalone `actionlint`
  calls `exec.LookPath("shellcheck")`; if shellcheck isn't on PATH it
  **silently disables** shellcheck rules (verbose-only log). `brew style`
  passes the absolute shellcheck path explicitly so it always runs.
  ⇒ Local repro requires **both** in PATH: `mise.toml` provides both.
- actionlint's shellcheck integration **always disables** these SC rules
  inside `${{ … }}` substitution blocks because of false positives:
  SC1091, SC2050, SC2154, SC2157, SC2043, SC2194. Don't expect them to fire.
- Use `shell: bash` not `shell: /bin/bash` in workflow `run:` steps; the
  latter can confuse actionlint's shell detection.

## Action versions (current, all node24)

`actions/checkout@v7`, `jdx/mise-action@v5`,
`Homebrew/actions/setup-homebrew@main` (upstream cuts date tags like
`2026.12.16.1` several times a week; tracking `main` avoids a dependabot
PR per tag).

When bumping any, check `runs.using:` in the action's `action.yml`; refuse
anything still on `node20`.

## Adding a new cask

1. **Probe vendor API**: confirm there's a version source reachable from
   GitHub's US runners without CAPTCHA (it becomes the `livecheck` block;
   prefer a version JSON over a `-latest` redirect, see "Bump flow") and a
   download endpoint. Document whether the download endpoint requires a
   session / captcha / signature.
2. **Inventory bundle IDs**: mount the DMG (`hdiutil attach -nobrowse
   -readonly <file>.dmg`) or expand the pkg (`pkgutil --expand-full
   <file>.pkg <dir>`), enumerate all `Info.plist` bundle IDs (main +
   helpers + embedded apps, `plutil -extract CFBundleIdentifier raw
   <Info.plist>`) — these drive the `zap` stanza. Don't guess.
3. **Decide route**:
   - **Public CDN, no CAPTCHA** → cask `url` points at the vendor CDN
     directly. Skip steps 4–5.
   - **CAPTCHA-gated** → continue with steps 4–5.
4. **Worker vendor module**: add `worker/src/vendors/<vendor>.ts` that
   exports vendor resolver functions (e.g. `resolveById(id)` and/or
   `resolveByVersion(v)`) and a `Hono` sub-app, mount it under a
   vendor-named path in `worker/src/index.ts`. Use `redirectProxy` from
   `worker/src/lib/proxy.ts` and the shared `USER_AGENT` constant.
5. **Worker tests**: drop a `worker/src/vendors/<vendor>.test.ts` mirroring
   `ugnas.test.ts` — mock `globalThis.fetch`, assert success + non-2xx +
   missing-field cases.
6. **Cask**: add `Casks/<name>.rb` with `#{version}` interpolation in `url`
   and a `livecheck` block that emits the full `version` string (composite
   when the URL needs more than the version).
7. **Done with workflows**: `bump.yml` livechecks every cask in the tap;
   `ci.yml` and `worker.yml` are tap-wide / path-filtered. No workflow
   edits needed.

## Commit style

Conventional commits, **Chinese commit messages** (see `git log`). Type +
short Chinese subject, optional body with explanation of the *why*, not
the *what*.

## Things deliberately not done

- **`auto_updates true` kept** — UGREEN ships its own updater inside the
  app, brew won't fight it.
- **No `pkgutil:` / `launchctl:` / `signal:` in `.app` casks** —
  `ugreen-nas` ships a plain `.app` bundle in a DMG, so there's no pkg
  receipt to drop and no launchd agents observed.
  Don't cargo-cult these onto `.app` casks. Real `.pkg` casks
  (`roxy-browser`) DO require `pkgutil:` to clear the install receipt
  on uninstall.
- **No `--new` flag on `brew audit`** in CI. See above.
- **No `@cloudflare/vitest-pool-workers`** — tests don't need the Workers
  runtime to validate the pure resolver logic. If you ever want to test
  `redirectProxy` cache behavior end-to-end, add it then; not before.
- **No bespoke bump scripts.** A Ruby bumper per cask used to duplicate
  livecheck + `bump-cask-pr`; it broke on new Homebrew cops and its strict
  URL-drift check failed on harmless CDN redirect changes. It went away
  together with roxy's pkg-postinstall host scan and UGREEN's MD5 check —
  `homebrew/homebrew-cask` does neither.
- **No bump PRs and no PAT.** See "Bump flow".
- **No per-cask bump workflow.** `bump.yml` is the only one.
- **No nix flake / `.envrc`.** `mise.toml` is the only toolchain manager.
- **No `opencode.json` / `.cursor*` / `CLAUDE.md` / `.github/copilot-instructions.md`.**
  This file is the single source of agent context.
- **No pre-commit / husky / lefthook.** CI is the only enforcement layer;
  `.git/hooks/*.sample` are git's default templates, not installed.
