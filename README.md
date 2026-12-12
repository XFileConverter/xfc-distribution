# xfc-distribution

Portable bundles of [XFileConverter](https://xfileconverter.github.io/xfc-docs/) and the scripts
that install them. Design: xfc-docs `design/distribution.md` (phase 5).

## Install

**Windows:** the installer, `xfileconverter-setup-windows-x86_64.exe` from the
[latest release](https://github.com/XFileConverter/xfc-distribution/releases/latest) (recommended), or in PowerShell:

```powershell
irm https://xfileconverter.github.io/xfc-distribution/install.ps1 | iex
```

**Linux, macOS:**

```sh
curl -fsSL https://xfileconverter.github.io/xfc-distribution/install.sh | sh
```

See [Installing](https://xfileconverter.github.io/xfc-docs/installing/) for options and manual downloads.

## What is here

| Path | What |
|---|---|
| `build/bundle.py` | Builds the bundle for the machine it runs on: `python -m xfc_manager init` from the public registry into a clean folder, cleanup, notices, archive. |
| `site/` | `install.sh`, `install.ps1` and a small page, served by GitHub Pages (`pages.yml`). |
| `installer/xfc.iss` | The Windows installer (Inno Setup 7); `build/installer_modules.py` writes its module list from `modules.tsv`, `installer.yml` builds and tests it. |
| `tests/smoke.sh`, `tests/smoke.ps1` | Install a bundle through the install script, convert, check for updates, move the folder, convert again. |
| `.github/workflows/bundles.yml` | Build on each platform, then smoke-test on a fresh runner without Python (a Debian container on Linux). |

Platforms: `linux-x86_64`, `linux-aarch64` (glibc), `windows-x86_64`, `macos-aarch64`.

## Build locally

```sh
uv run --no-project -p 3.13 python -I build/bundle.py --out dist
(cd dist && sha256sum *.tar.gz *.zip > SHA256SUMS)   # whichever exists
sh tests/smoke.sh dist        # or: pwsh tests/smoke.ps1 dist (changes your user Path briefly)
```

## Release

Push a tag `v0.x.y`; `release.yml` builds and smoke-tests all four bundles and publishes them with
`SHA256SUMS` and a build provenance attestation. The bundles hold the newest released modules at
build time and update themselves afterwards, so a new bundle is only needed now and then (for
example when a new user would otherwise download many updates at the first start).

The bundles and scripts are not code-signed. The install scripts don't trigger browser download
warnings; for a manual download, the docs show how to get past SmartScreen or Gatekeeper.
