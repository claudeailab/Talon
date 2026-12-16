# Talon – repository rules

## Git workflow (owner's standing instruction)
- Every change is committed and pushed **directly to `main`** automatically. No pull requests.
- Do not keep other branches: if a session starts on a different branch, merge its work into
  `main`, push `main`, then delete that branch locally and on `origin`.
- After every push, delete **all** leftover non-`main` branches on `origin` (including ones from
  other sessions) once their commits are contained in `main`.
- Raise `__version__` in `backend/talon/__init__.py` with every change to the Talon **software**
  (patch bump, e.g. 1.0.1 → 1.0.2), so it is published as a release. Text and website only
  (README and other `*.md`, `site/`, `docs/`) and the iPhone app (`ios/`) do **not** bump Talon's
  version or CHANGELOG.md: installed NAS systems must not get an update for them. There is a single
  workflow (`ci.yml`, one run per push): it tests/releases Talon only when the software changed,
  publishes the website when `site/` or its images changed, and builds the iPhone app (job `ios`) only when code in `ios/` changed (not `*.md`).
  The App Store upload (job `appstore`) runs only when started by hand: never send anything to
  Apple (uploads, submissions) without asking the owner first. Never add a second
  workflow that runs on push. Keep GitHub Actions runs few (the owner's
  minutes are limited): group related changes into one push instead of pushing every small fix.
  When building a set of features, build and check them all first, then push once (one version bump).
- Add a `## <version>` section to the top of `CHANGELOG.md` with 1–3 short bullet points
  ("- Shorter install command"). They become the GitHub release notes.
- The project is named **Talon** and lives at `claudeailab/Talon`. Never use the old names.

## Before pushing
- `cd backend && python -m pytest -q tests`
- `shellcheck -S warning install.sh uninstall.sh`
- If anything in `frontend/` changed: `cd frontend && npm run build` and commit `backend/talon/web/`
  and `site/guide.json` (the website's Documentation page, generated from the in-app guide)
  (the installer ships the pre-built UI; CI fails if it is stale).
- Raise `__version__` in `backend/talon/__init__.py` when the software changed (see above). On push to `main` the single
  CI workflow tests, then releases it and publishes the website, only if the tests pass.
  Do not start it manually.

## Automation
`.github/workflows/auto-merge.yml` merges any pushed non-main branch into `main` and deletes it,
so even a session that can only push to its own branch ends up on `main`.
