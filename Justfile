set shell := ["bash", "-ceuo", "pipefail"]

[private]
default:
    @just --list

# Run the bump workflow on GitHub for one cask. Example: `just bump ugreen-nas`.
bump CASK:
    gh workflow run bump.yml -f cask={{CASK}}

# Lint GitHub workflows (actionlint+shellcheck).
style:
    actionlint .github/workflows/*.yml

[private]
worker-deps:
    cd worker && pnpm install --frozen-lockfile

# Worker: tsc typecheck + vitest.
worker-test: worker-deps
    cd worker && pnpm run typecheck && pnpm test

# Worker: live dev server at http://localhost:8787.
worker-dev: worker-deps
    cd worker && pnpm run dev

# Worker: deploy to Cloudflare (CI handles main; use this for ad-hoc deploys).
worker-deploy: worker-deps
    cd worker && pnpm run deploy
