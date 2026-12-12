# RFC-001: Declarative Debian 13 Runtime Base Image for imgcompress

| Field | Value |
| --- | --- |
| RFC ID | RFC-001 |
| Status | Draft (Open for Maintainer Discussion) |
| Date | 2026-12-12 |
| Target Files | `Dockerfile`, `scripts/extract_deps.sh`, `docker/debian13-base.yml` |

## 1. Summary

This RFC proposes a declarative Debian 13 runtime base image for `imgcompress`.
The proposal uses the Docker Hardened Images (DHI) BuildKit frontend (`# syntax=dhi.io/build:2-debian13`).
This change removes the manual library extraction script (`scripts/extract_deps.sh`) and SysV init stubs from `Dockerfile`.

This document does not lock in a build pipeline or Python runtime strategy.
Instead, it lists the technical trade-offs so the project maintainer can choose the preferred approach before implementation.

## 2. Current State and Problems

### 2.1 How the Current Dockerfile Works

In `Dockerfile`, Stage 2 (`backend-build-stage`) starts from `dhi.io/debian-base:trixie-debian13-dev`.
That stage performs these steps to prepare OS runtime dependencies for Stage 3 (`final-stage`):

1. Create dummy scripts for `/usr/sbin/update-rc.d`, `/usr/sbin/invoke-rc.d`, and `/usr/sbin/policy-rc.d` so `x11-common` `postinst` does not fail.
2. Run `apt-get install` for `ghostscript`, `dumb-init`, `libstdc++6`, `libgomp1`, and 14 image libraries.
3. Run `scripts/extract_deps.sh /usr/bin/gs` to extract `.so` files with `ldd` and data files with `dpkg -L` into `/dpkg-export`.
4. Run `ldconfig` and copy `/etc/ld.so.cache` into `/dpkg-export`.
5. Copy `/dpkg-export/` into `dhi.io/debian-base:trixie-debian13` in Stage 3.

### 2.2 Problems with the Current Approach

- **Fragile manual extraction:** `scripts/extract_deps.sh` relies on a hardcoded list of Debian data packages (`libgs10-common`, `fonts-urw-base35`, `poppler-data`, and related packages). Upstream Debian package renames or layout changes can break EPS or PS conversion without a build error.
- **Incomplete package metadata in the final image:** Copying raw files from `/dpkg-export/` bypasses `dpkg`. As a result, SBOM generators and Trivy cannot track extracted OS libraries accurately through Debian package records.
- **Unused OS packages in the builder stage:** `Dockerfile` installs 14 image libraries (including `libheif1`, `libimagequant0`, `libwebp7`, and `libgif7`). However, `scripts/extract_deps.sh` scans only `/usr/bin/gs`. The builder installs packages that do not reach the final image.
- **High workaround complexity:** The SysV init stubs, apt mirror retry loop, `extract_deps.sh`, and manual `ld.so.cache` copy add complexity that is difficult to audit and maintain.

## 3. Proposed Solution

### 3.1 Declarative DHI Runtime Base Specification

We create a declarative DHI base definition in `docker/debian13-base.yml`.
This file adapts the official DHI catalog file `image/debian-base/debian-13/13.yaml` (Apache-2.0 license, compatible with `GPL-3.0-or-later`).

BuildKit resolves, installs, and records all packages directly in the Debian package database of the runtime image.
As a result, Stage 2 in `Dockerfile` no longer needs `ghostscript`, SysV init stubs, `scripts/extract_deps.sh`, or `/dpkg-export/`.

### 3.2 Minimal OS Runtime Dependency List

The proposed runtime base adds only four packages on top of official DHI Debian 13 Base:

- `dumb-init`: Runs as PID 1 in `ENTRYPOINT` to forward signals and reap zombie processes.
- `ghostscript`: Provides `/usr/bin/gs` so Pillow can rasterize EPS and PS files. APT automatically resolves its transitive dependencies (`libgs10`, `libgs10-common`, `fonts-urw-base35`, `poppler-data`, and required `.so` libraries).
- `libgomp1`: Provides the GNU OpenMP runtime library for `onnxruntime` and `rembg`.
- `libstdc++6`: Provides the GNU C++ standard runtime library for `onnxruntime` and compiled Python extensions.

### 3.3 Why We Omit the Other 14 Image Libraries

We omit `libjpeg62-turbo`, `libpng16-16` (`libpng16-16t64` on Debian 13), `libtiff6`, `libwebp7`, `libopenjp2-7`, `libimagequant0`, `libheif1`, `liblcms2-2`, `libfreetype6`, `libharfbuzz0b`, `libfribidi0`, `libxcb1`, `zlib1g`, and `libgif7` from the explicit list for these reasons:

1. **Bundled wheels:** The Python packages in `requirements.txt` (`pillow`, `pillow_heif`, `pyheif`, and `pypdfium2`) install pre-built `manylinux` wheels on `linux/amd64` and `linux/arm64`. Each wheel bundles its own shared libraries.
2. **Verified behavior:** In the current `Dockerfile`, `scripts/extract_deps.sh` runs `ldd` only on `/usr/bin/gs`. Standalone packages such as `libheif1`, `libimagequant0`, `libwebp7`, and `libgif7` do not enter the final image, and all tests pass without them.
3. **Automatic transitive resolution:** APT automatically installs every shared library that `/usr/bin/gs` requires (`libjpeg62-turbo`, `libpng16-16t64`, `libtiff6`, `libopenjp2-7`, `liblcms2-2`, `libfreetype6`, and `zlib1g`) through `ghostscript`.
4. **Smaller CVE surface:** Omitting unused OS packages reduces Trivy findings. In particular, `libheif1` pulls video codec libraries (`libde265`, `libdav1d`, `libaom3`) that often receive security advisories.

### 3.4 Upstream Debian Repository Resolution

Inspection of `http://dhi.io/deb/debian/main/dists/trixie/main/binary-amd64/Packages.gz` and a local `dhi.io/build:2-debian13` build test confirm that:

- `dumb-init`, `libgomp1`, `libstdc++6`, and the shared libraries `libpng16-16t64`, `libtiff6`, `libjpeg62-turbo`, `libopenjp2-7`, `liblcms2-2`, and `x11-common` install as DHI-hardened (`+dhi`) builds from `dhi.io/deb/debian/main`.
- `ghostscript` (along with `libgs10`, `libgs10-common`, `libgs-common`, and `poppler-data`) does **not** exist in `dhi.io/deb/debian/main`.
- `dhi.io/build:2-debian13` automatically falls back to upstream Debian 13 for packages that do not exist in `dhi.io/deb/debian/main`. As a result, `docker/debian13-base.yml` keeps only the single official DHI repository entry and still resolves `ghostscript` (`10.05.1~dfsg-1+deb13u3`) without manual `deb.debian.org` lines.
- All installed packages appear cleanly in `/var/lib/dpkg/status.d/`.
- `libimagequant0` does not exist in `dhi.io/deb/debian/main` and is not needed at runtime.

### 3.5 Why We Do Not Need a Custom `-dev` Base Image

The project does not need a custom DHI `-dev` base YAML file:

- Artifacts in Stage 2 (`backend-build-stage`) do not ship in the final image.
- Python packages in `requirements.txt` do not require OS `-dev` header packages during `uv pip install`.
- In our `docker-bake.hcl` prototype, Stage 2 reuses `FROM runtime-base AS backend-build-stage` directly because `runtime-base` already contains `bash`, `coreutils`, `ca-certificates`, `libstdc++6`, and `libgomp1`.
- Reusing `runtime-base` removes all `apt-get` calls and removes `dhi.io/debian-base:trixie-debian13-dev` from `Dockerfile`. It also avoids `apt` dependency conflicts (such as `gcc-14-base` version drift on pinned `-dev` digests).
- Maintaining a second custom YAML file would double catalog synchronization effort with no runtime benefit.

## 4. Decision Points for the Maintainer

Before any implementation PR opens, the maintainer must decide on three questions.

### Decision 1: Adopt a Declarative DHI Base or Keep `extract_deps.sh`?

| Option | Description | Pros | Cons |
| --- | --- | --- | --- |
| **1A (Proposed)** | Adopt `docker/debian13-base.yml` and delete `scripts/extract_deps.sh`. | Clean dpkg database, accurate SBOM and Trivy scans, no SysV stubs or manual `.so` copying. | Adds a new build artifact (`docker/debian13-base.yml`) to the build workflow. |
| **1B (Status Quo)** | Keep `scripts/extract_deps.sh` and remove only unused packages from `Dockerfile`. | Zero CI or workflow changes. | Keeps fragile manual extraction and incomplete dpkg metadata in the final image. |

### Decision 2: How to Build and Connect the Runtime Base Image?

Currently, 10 places across `Makefile`, `scripts/`, `.github/workflows/ci-auto-merge.yml`, and `.github/workflows/deploy-docker-image.yml` call `docker buildx build .` or `docker/build-push-action@v7` for the application image.

| Option | Description | Pros | Cons |
| --- | --- | --- | --- |
| **2A: `docker-bake.hcl` with Named Context** | Build `docker/debian13-base.yml` as target `runtime-base` and pass it into `Dockerfile` (`FROM runtime-base AS final-stage`) in one Bake command. | No separate registry repository. No separate publish workflow. PRs test YAML changes immediately. BuildKit caches base layers automatically. Stage 2 can also reuse `runtime-base` with zero `apt-get` calls. | Requires updating build commands in `Makefile`, `scripts/`, and GitHub Actions from `build` to `bake`. Plain `docker build .` without Bake does not work unless a registry fallback exists. Uncached `fetch package locations` in `dhi.io/build:2-debian13` adds about 25 to 30 seconds. |
| **2B: Publish Base Image to GHCR** | Add a scheduled workflow (similar to `deploy-dev-container-image.yml`) to publish `ghcr.io/<owner>/imgcompress-base`, then reference it in `Dockerfile` by digest. | Zero changes to existing `docker buildx build .` commands and CI build steps. External contributors can run `docker build .` directly. | Requires maintaining a new GHCR repository, a scheduled rebuild workflow, and an extension to `refresh-dockerfile-digests.yml` (which currently refreshes only `dhi.io/...` digests). YAML edits require a base push before app PRs can test them. |

### Decision 3: Which Python Runtime Must the Final Image Use?

| Option | Description | Pros | Cons |
| --- | --- | --- | --- |
| **3A: `debian-base` 13 YAML + `uv` Standalone Python (Current Draft)** | Keep `uv python install 3.11` in Stage 2 and copy `/container/python` into the `debian-base` 13 runtime image. | Minimal YAML with no Python version pins. Easy Python upgrades in `Dockerfile`. Avoids Debian Python packaging CVEs such as `CVE-2026-6100`. | Copies standalone Python from builder to final stage. |
| **3B: DHI Python 3.11 Runtime YAML + `dhi.io/python:3.11-debian13-dev` Builder** | Build the runtime base from DHI `python/3.11.yaml` (without `pip`, `setuptools`, and `wheel`, and without hardcoded version pins). Set `UV_PYTHON_DOWNLOADS=never` in Stage 2 so the venv uses `/usr/bin/python3.11`. | Single OS-managed Python runtime with DHI SBOM coverage. Removes `/container/python` copy. | Requires checking `CVE-2026-6100` patch status in DHI Python 3.11. Requires verifying venv symlink compatibility between builder and runtime stages. |

## 5. Verification

### 5.1 Local Prototype Results (`linux/amd64`)

We tested `Option 1A` + `Option 2A` + `Option 3A` locally with `docker-bake.hcl` and `docker/debian13-base.yml`:

- **DHI runtime base build:** Succeeded with only the single DHI repository line. `x11-common` installed without SysV init stubs. Ghostscript `10.05.1` rendered PNG output as `nonroot` without a manual `/etc/ld.so.cache` file.
- **Full application build:** `docker buildx bake -f docker-bake.hcl app-local` succeeded (`499MB` compressed content size, including the `176MB` `u2net` model). `Dockerfile` dropped about 70 lines of workaround code.
- **Runtime format checks:** Pillow (`12.3.0`), EPS rasterization through Ghostscript, AVIF roundtrip through `pillow_heif`, `onnxruntime` (`1.26.0`), and cached `rembg` (`u2net`) session loading all passed.
- **Container healthcheck:** Live startup with `dumb-init` and `entrypoint.py` passed `python /container/healthcheck.py`.
- **OS vulnerability scan:** Trivy (`aquasec/trivy:0.70.0`, `--severity HIGH,CRITICAL --ignore-unfixed`) reported **0** Debian 13.8 OS vulnerabilities. *(Trivy reported 30 Python package findings from `pillow 12.3.0` and `rembg 2.0.75` in `requirements.txt`, unrelated to the base image.)*

### 5.2 Required Checks Before Merge

After the maintainer selects the preferred options, the implementation PR must pass all checks below before merge:

1. **Multi-arch DHI YAML build:** Build `docker/debian13-base.yml` for both `linux/amd64` and `linux/arm64` with `dhi.io/build:2-debian13`.
2. **Vulnerability scan:** Run `make scan` (Trivy with `--severity HIGH,CRITICAL --ignore-unfixed --exit-code 1`) and confirm zero HIGH or CRITICAL OS findings.
3. **Full CI and E2E verification:** Run unit, integration, and Playwright E2E tests (`make simci`). Verify EPS/PS conversion (`ghostscript`), HEIC/AVIF conversion (`pillow_heif`), PDF conversion (`pypdfium2` and `fpdf2`), and background removal (`rembg` and `onnxruntime`).

## 6. Questions for Upstream Discussion

You can copy these questions when you open a GitHub Discussion or Issue with the maintainer:

1. Do you want to replace `scripts/extract_deps.sh` with a declarative DHI runtime base image (`Option 1A`), or do you prefer to keep the current Dockerfile structure (`Option 1B`)?
2. If we adopt a declarative base image, do you prefer `docker-bake.hcl` with a single-pass named context (`Option 2A`) or a separately published base image on GHCR (`Option 2B`)?
3. Do you prefer to keep `uv` standalone Python on top of `debian-base` 13 (`Option 3A`), or move back to DHI Python 3.11 (`Option 3B`)?
4. Are you comfortable with the automatic upstream Debian 13 fallback for `ghostscript` inside `dhi.io/build:2-debian13`, given that `dhi.io/deb/debian/main` does not carry `ghostscript`?
