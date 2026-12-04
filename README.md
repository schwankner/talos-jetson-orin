# Talos Linux on NVIDIA Jetson Orin — GPU Compute / CUDA

[![Talos](https://img.shields.io/badge/Talos-v1.14.7-blue)](https://github.com/siderolabs/talos/releases/tag/v1.14.7)
[![Kubernetes](https://img.shields.io/badge/Kubernetes-v1.37.1-blue)](https://kubernetes.io/)
[![Kernel](https://img.shields.io/badge/kernel-6.18.65--talos-orange)](https://github.com/siderolabs/pkgs)
[![nvgpu](https://img.shields.io/badge/nvgpu-39.2.1--jp7-green)](https://gitlab.com/nvidia/nv-tegra/tegra/kernel-src/linux-nvgpu)
[![License: MPL 2.0](https://img.shields.io/badge/License-MPL_2.0-brightgreen.svg)](LICENSE)
[![Build](https://github.com/schwankner/talos-jetson-orin/actions/workflows/release.yaml/badge.svg)](https://github.com/schwankner/talos-jetson-orin/actions/workflows/release.yaml)

Run [Talos Linux](https://www.talos.dev/) on any **NVIDIA Jetson Orin** module with real CUDA GPU
compute in Kubernetes pods. One USB image boots the entire Orin family (AGX Orin, Orin NX, Orin Nano)
— all share the T234 SoC, GA10B GPU (SM 8.7), and UEFI boot path.

Tested on **Jetson Orin NX 16 GB** (reComputer J4012) and **Jetson AGX Orin 64 GB** (devkit, P3701-0005).
GPU inference performance on the Orin NX vs. native JetPack 6.2:

| Model | Talos (this image) | JetPack 6.2 native | Parity |
|---|---|---|---|
| qwen2.5:0.5b | **64.6 tok/s** | 66.5 tok/s | 97% |
| qwen3:4b | **16.4 tok/s** | 19.5 tok/s | 84% |

All layers on GPU (`cuda_jetpack6`, SM 8.7), 15.3 GiB VRAM available, MAXN power mode.

---

## How it works

Running Jetson Orin GPU in Kubernetes requires solving a problem that standard NVIDIA tooling
does not address: **the Talos mainline kernel ships a `tegra-drm.ko` that is ABI-incompatible
with NVIDIA's out-of-tree `host1x.ko`**, so the DRM render node (`/dev/dri/renderD128`) never
appears, and `libcuda.so` cannot enumerate the GPU.

This project builds **NVIDIA's complete out-of-tree GPU stack** as a Talos system extension, by
default from NVIDIA's own JetPack 7.2 sources (`jetson_39.2.1` on
[gitlab.com/nvidia/nv-tegra](https://gitlab.com/nvidia/nv-tegra)):

```
ivc_ext.ko, tegra_hv.ko  hypervisor helpers (built into NVIDIA's kernel, not into Talos')
host1x.ko         syncpoint allocator (base for all other modules)
host1x_fence.ko   fence/sync primitives
host1x_nvhost.ko  bridge between host1x and DRM
nvhwpm.ko         hardware performance monitoring (tegra-drm dependency)
tegra_drm.ko      headless DRM driver (creates /dev/dri/renderD128)
nvmap.ko          GPU memory allocator
mc_utils.ko       memory controller bandwidth helper
nvgpu.ko          GA10B Ampere CUDA driver
```

`tegra-drm.ko` is built against the same `host1x` ABI, so symbols match. The DRM render node
appears at boot, and `libcuda.so` from JetPack 7.2 (r39.2.1) can open it to initialize the GPU.

For Kubernetes GPU access, a custom CDI (Container Device Interface) stack injects:
- All `/dev/nvgpu/igpu0/*` character devices
- `/dev/dri/renderD128` (DRM render node)
- JetPack userspace libraries (`libcuda.so`, `libnvrm_gpu.so`, etc.) from NVIDIA's APT

No `privileged: true`, no manual `/dev` bind-mounts in pod specs.

---

## Two driver lines: r36 (JetPack 6) and r39 (JetPack 7.2)

NVIDIA currently ships two Jetson Linux lines for Orin:

- **r36 / JetPack 6.x** (latest r36.5): CUDA 12.6, Ubuntu 22.04, kernel 5.15 in NVIDIA's BSP.
- **r39 / JetPack 7.2** (r39.2.x, mid-2026): CUDA 13.2, Ubuntu 24.04, kernel 6.8 in NVIDIA's BSP. JetPack 7.0
  (r38) and 7.1 supported only Jetson Thor. 7.2 is the first JetPack 7 release that officially supports Orin:
  the [r39.2.1 Developer Guide](https://docs.nvidia.com/jetson/archives/r39.2.1/DeveloperGuide/) lists AGX Orin,
  Orin NX and Orin Nano next to Thor.

NVIDIA's support covers its own BSP kernel, not Talos, for both lines. This project builds the GPU modules for
the Talos kernel (6.18) and provides one image per line. **r39 is the default.**

| | r39 (default) | r36 (optional) |
|---|---|---|
| GPU module sources | NVIDIA's own `jetson_39.2.1` sources, patched here (OE4T has no r39 branch for Orin) | [OE4T](https://github.com/OE4T) `patches-r36.5` (NVIDIA's r36 sources, ported to newer kernels) |
| CUDA driver | 13.2 | 12.6; 13.2 opt-in through [`CUDA_COMPAT`](#cuda-13-r36-line) |
| Installer | `custom-installer-jp7` | `custom-installer` |
| Machine config patch | `manifests/talos/machine-patch.yaml` | `manifests/talos/machine-patch-r36.yaml` |
| GPU manifests | `manifests/gpu/cdi-setup.yaml`, `container-toolkit.yaml`, `device-plugin.yaml` (NVIDIA's device plugin) | `manifests/gpu/cdi-setup-r36.yaml`, `device-plugin-r36.yaml` |
| Tested on | Orin NX 16 GB, AGX Orin 64 GB | Orin NX 16 GB, AGX Orin 64 GB |

- **Same speed.** On the same board and clock, both lines give the same Ollama throughput, and CUDA 12 apps
  (for example Ollama's `cuda_jetpack6` backend) run on the r39 driver.
- **Firmware does not have to match.** The r39 image ran on r36.5, r39.2.0 and r39.2.2 QSPI firmware on the
  Orin NX and the AGX Orin, and the r36 image ran on r39.2.0 QSPI firmware, all at full speed
  ([table](docs/jetpack7.md#firmware-and-image-combinations)). Both test boards now run r39.2.2, the newest
  Jetson Linux release.
- **One line per node.** Both lines ship modules with the same names, so one image cannot contain both. To
  switch a node, change the module list in the machine config, upgrade to the other installer and apply the
  other CDI manifest ([steps](docs/jetpack7.md#firmware-and-image-combinations)).
- **Which to use.** r39: it is NVIDIA's current release for Orin, has CUDA 13.2 natively and runs on both
  firmware lines, so one image serves all Orin boards. r36 stays available, for example for nodes that must keep
  the JetPack 6 userspace.

---

## Requirements

- Jetson Orin module (AGX Orin, Orin NX 16/8 GB, Orin Nano 8/4 GB)
- EDK2 UEFI in SPI flash (factory default on all Orin modules)
- USB stick (16 GB+) for flashing
- `talosctl` v1.14.7: https://github.com/siderolabs/talos/releases/tag/v1.14.7

> **Xavier, TX2, classic Nano**: different GPU architecture — not supported.

---

## Quick Start

### 1. Flash the USB image

Download the latest r39 `.raw` (`talos-usb-nvgpu39.2.1-jp7*.raw`) from
[Releases](https://github.com/schwankner/talos-jetson-orin/releases):

```bash
# macOS (replace N with disk number from: diskutil list)
sudo dd if=talos-jetson-orin-*.raw of=/dev/rdiskN bs=4m && sync

# Linux (replace X with your USB drive from: lsblk)
sudo dd if=talos-jetson-orin-*.raw of=/dev/sdX bs=4M status=progress && sync
```

Boot your Jetson from the USB stick. Talos enters maintenance mode and waits for configuration.

### 2. Generate machine config

```bash
git clone https://github.com/schwankner/talos-jetson-orin.git
cd talos-jetson-orin

NODE_IP=<jetson-ip>
CLUSTER_NAME=jetson

talosctl gen config "${CLUSTER_NAME}" "https://${NODE_IP}:6443" \
  --config-patch @manifests/talos/machine-patch.yaml \
  --config-patch @manifests/talos/machine-patch-cdi.yaml \
  --output-types controlplane \
  --output controlplane.yaml
```

### 3. Apply config and bootstrap

```bash
export TALOSCONFIG=talosconfig

# Apply config (installs Talos to NVMe, reboots automatically)
talosctl apply-config --insecure --nodes "${NODE_IP}" \
  --file controlplane.yaml \
  --config-patch @manifests/talos/machine-patch.yaml \
  --config-patch @manifests/talos/machine-patch-cdi.yaml

# Wait for node to come back, then bootstrap etcd
talosctl bootstrap --nodes "${NODE_IP}"

# Get kubeconfig
talosctl kubeconfig ./kubeconfig --nodes "${NODE_IP}"
```

### 4. Deploy the GPU stack

```bash
export KUBECONFIG=kubeconfig

# Driver root: downloads the JetPack 7.2 (r39.2.1) libs and NVIDIA's CSV files (~190 MB from NVIDIA APT)
kubectl apply -f manifests/gpu/cdi-setup.yaml
kubectl rollout status daemonset/nvidia-cdi-setup -n nvidia-system --timeout=600s

# NVIDIA's container toolkit (installs the CDI hook) and NVIDIA's device plugin (nvidia.com/gpu)
kubectl apply -f manifests/gpu/container-toolkit.yaml -f manifests/gpu/device-plugin.yaml

# r36 image instead: cdi-setup-r36.yaml and device-plugin-r36.yaml

# Power mode: sets GPU to MAXN (918 MHz) for maximum inference performance
kubectl apply -f manifests/gpu/power-mode.yaml
```

### 5. Deploy Ollama

```bash
kubectl apply -f manifests/ollama/ollama-cdi.yaml

# Pull a model
curl -X POST http://${NODE_IP}:31434/api/pull \
  -H 'Content-Type: application/json' \
  -d '{"name":"qwen2.5:0.5b"}'

# Run inference
curl -X POST http://${NODE_IP}:31434/api/generate \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen2.5:0.5b","prompt":"Hello!","stream":false}' \
  | python3 -c "import json,sys; d=json.load(sys.stdin); print(f'{d[\"eval_count\"]/(d[\"eval_duration\"]/1e9):.1f} tok/s')"
```

Expected: **~65 tok/s** on Orin NX 16 GB.

For the r36 line, use `machine-patch-r36.yaml`, `cdi-setup-r36.yaml` and the r36 image instead.

---

## Architecture

### System extension: nvidia-tegra-nvgpu

Built from NVIDIA's out-of-tree sources and installed as a Talos system extension: on the r39
line from NVIDIA's `jetson_39.2.1` repositories on gitlab.com/nvidia/nv-tegra (`linux-nvgpu`,
`linux-nv-oot`, `linux-hwpm`), on the r36 line from the OE4T forks
([linux-nv-oot](https://github.com/OE4T/linux-nv-oot), [linux-nvgpu](https://github.com/OE4T/linux-nvgpu)).

Key insight: the Talos mainline kernel ships `tegra-drm.ko` built against the **vanilla upstream
`host1x` ABI**. NVIDIA's out-of-tree `host1x.ko` has extensive GA10B syncpoint changes that break
symbol compatibility. When it is loaded first, the vanilla `tegra-drm.ko` fails to load
(`Unknown symbol host1x_job_alloc, err -22`), so `/dev/dri/renderD128` never exists and
`cuInit` returns `801 = CUDA_ERROR_NOT_SUPPORTED`.

The fix: build `tegra-drm.ko` from the **same source tree** as `host1x.ko`. They share the same
ABI — the module loads, the DRM render node appears, CUDA works. `tegra-drm` is built headless,
without its display code: the Orin display is driven by nvdisplay, not by tegra-drm.

### CDI (Container Device Interface)

#### r39 line (default): NVIDIA's device plugin

Three DaemonSets in `nvidia-system`, two of them NVIDIA's own images:

1. `nvidia-cdi-setup` ([`cdi-setup.yaml`](manifests/gpu/cdi-setup.yaml)) builds the driver root
   `/var/lib/nvidia-tegra-csvroot`. It unpacks six pinned debs of Jetson Linux 39.2.1 from NVIDIA's
   APT (`som` component, about 190 MB download, about 540 MB on disk, once per version). NVIDIA's
   CSV files come with them, and NVIDIA's `nv-load-gpu-libs.sh` writes `l4t.csv` as on JetPack.
   The DaemonSet also opens the GPU device nodes for the containers and removes files of the old setup.
2. `nvidia-container-toolkit` ([`container-toolkit.yaml`](manifests/gpu/container-toolkit.yaml)):
   NVIDIA's toolkit image v1.20.2, only used to install `nvidia-cdi-hook` to `/var/lib/nvidia/toolkit`.
   The hook needs the `glibc` extension, which is part of the r39 image.
3. `nvidia-device-plugin` ([`device-plugin.yaml`](manifests/gpu/device-plugin.yaml)): NVIDIA's
   k8s-device-plugin v0.20.2 in Tegra CSV mode. It reads the CSV files from the driver root, writes the
   CDI spec `/var/run/cdi/k8s.device-plugin.nvidia.com-gpu.json` and registers `nvidia.com/gpu`.

A GPU pod only requests `nvidia.com/gpu: 1`. The kubelet hands the CDI device to containerd, and
containerd injects:
- the device nodes: `/dev/nvgpu/igpu0/*`, the `/dev/nvhost-*-gpu` nodes, `/dev/dri/card0`,
  `/dev/dri/renderD128`, `/dev/nvmap`, `/dev/host1x-fence`
- the libraries from the driver root at their JetPack paths, among them `libcuda` and `libnvidia-ml` (NVML)
- NVIDIA's hooks `create-symlinks` and `update-ldcache`. The pod finds `libcuda.so.1` through
  `ldconfig`; no `LD_LIBRARY_PATH` and no annotation are needed.

To share the GPU between several pods, turn on time-slicing in the ConfigMap of `device-plugin.yaml`
and restart the plugin. Details and test results are in [docs/jetpack7.md](docs/jetpack7.md).

#### r36 line: own CDI spec and device plugin

The `nvidia-cdi-setup` DaemonSet of [`cdi-setup-r36.yaml`](manifests/gpu/cdi-setup-r36.yaml):
1. Downloads real JetPack r36.5 userspace libs from NVIDIA's public APT
2. Syncs the GPU firmware to NVMe `/var/fw-fresh` and points `firmware_class.path` there
   (BUGS.md, Bugs 1 and 27)
3. Writes `/var/run/cdi/nvidia-jetson.yaml` — the CDI spec containerd reads per pod

The own `jetson-device-plugin` ([`device-plugin-r36.yaml`](manifests/gpu/device-plugin-r36.yaml),
source in `plugins/jetson-device-plugin`) exposes `nvidia.com/gpu: 1`. On `Allocate` it returns the CDI
device `nvidia.com/gpu=0`, so GPU pods also only request the resource.

**CDI-injected into every GPU pod (r36):**
- `/dev/nvgpu/igpu0/*` — GPU command submission channels
- `/dev/dri/renderD128` — DRM render node (required for `cuInit`)
- `/dev/nvmap` — GPU memory allocator
- `/dev/host1x-fence` — host1x sync fences (needed by the CUDA 13 compat driver)
- `/var/lib/nvidia-tegra-libs/tegra` → `/usr/lib/aarch64-linux-gnu/nvidia` (JetPack libs)
- `/var/lib/nvidia-tegra-libs/nv_tegra_release` → `/etc/nv_tegra_release` (Jetson marker file, see below)
- `LD_LIBRARY_PATH=/usr/lib/aarch64-linux-gnu/nvidia:...`

The CDI `LD_LIBRARY_PATH` overrides one set in the pod spec, so library selection is a node-level
setting in the DaemonSet, not a per-pod one.

`/etc/nv_tegra_release` lets generic images run on the GPU. vLLM detects the CUDA platform through
NVML, which the r36 setup does not provide, and then falls back to looking for this file. Without it, vLLM from
PyPI fails at startup with `RuntimeError: Device string must not be empty`. The `cdi-writer` writes the
file before the spec (`# R36 (release), REVISION: 5.0, ...`).

After changing `cdi-setup-r36.yaml` or `cdi-setup.yaml`, restart the DaemonSet with
`kubectl -n nvidia-system rollout restart ds/nvidia-cdi-setup`. `kubectl apply` alone only updates the
ConfigMap, and the running pod keeps its old scripts. GPU pods that started before the new spec was
written keep the old injection until they are recreated.

### CUDA 13 (r36 line)

The r39 line has CUDA 13.2 natively. On the r36 line the driver is the JetPack r36.5 `libcuda` (CUDA 12.6). NVIDIA's CUDA forward-compatibility
package `cuda-compat-orin-13-2` runs a CUDA 13.2 user-mode driver on top of the same r36.5 BSP and
kernel modules, so CUDA 13 applications work without a new extension. To turn it on for all GPU
containers on the node, set `CUDA_COMPAT` in the `restore-libs` init container of
[`manifests/gpu/cdi-setup-r36.yaml`](manifests/gpu/cdi-setup-r36.yaml):

```yaml
          env:
            - name: CUDA_COMPAT
              value: "13.2"
```

```bash
kubectl apply -f manifests/gpu/cdi-setup-r36.yaml
kubectl -n nvidia-system rollout restart ds/nvidia-cdi-setup
```

`restore-libs` downloads the pinned package (`13.2.44429113`, sha256-checked) into
`/var/lib/nvidia-tegra-libs/compat-orin`, and the CDI spec mounts it at `/usr/local/cuda-compat-orin`
in front of the r36.5 libs. Setting the value back to `""` removes it again. The compat driver keeps
using the r36.5 `libnvcucompat.so`; the one from L4T r39 makes `cuInit` fail with 801.

Tested on the Orin NX 16 GB (2026-10-21):

| | Default | `CUDA_COMPAT=13.2` |
|---|---|---|
| `cuDriverGetVersion` | 12060 | 13020 |
| PTX JIT + kernel launch (sm_87), results checked | OK | OK |
| Ollama 0.20.5 | `library=CUDA driver=12.6` | `library=CUDA driver=13.2` |
| qwen2.5:0.5b, `num_predict` 200 | 65.4 / 66.4 / 66.1 tok/s | 65.3 / 66.2 / 66.2 tok/s |

### Power mode

The `jetson-power-mode` DaemonSet sets GPU and CPU clocks at boot:

| Mode | GPU | CPU | EMC | Notes |
|---|---|---|---|---|
| MAXN (default) | 918 MHz | 1984 MHz | 3199 MHz | Maximum inference performance |
| 25W | 408 MHz | 1497 MHz | dynamic | Balanced |
| 15W | 612 MHz | 1420 MHz | dynamic | Power saving |
| 10W | 612 MHz | 1190 MHz | dynamic | Minimum power |

Without MAXN mode, GPU runs at ~400-600 MHz and throughput is roughly halved.

The table is the Orin NX / Orin Nano profile (`p3767` in the device tree). On other Orin modules, such
as the AGX Orin (`p3701`), the DaemonSet only runs MAXN, at the limits the board reports: the highest
GPU devfreq frequency, `cpuinfo_max_freq` and all cores online. On an AGX Orin 64 GB that is GPU
1300.5 MHz, 12 cores at 2201.6 MHz and EMC 3199 MHz. Other `POWER_MODE` values fall back to MAXN with a
warning there, because their numbers are the Orin NX ones. The log line `Board: ...` shows which
profile was picked.

---

## Build from source

The GitHub Actions workflow builds the complete image:

```bash
# Trigger via GitHub Actions (push a tag)
git tag v1.0.0 && git push origin v1.0.0
```

Or build locally (requires Docker + ~2 hours on ARM64):

```bash
source scripts/common.sh
./scripts/build-extensions.sh   # builds kernel-modules + nvidia-tegra-nvgpu extension
./scripts/build-usb-image.sh    # assembles UKI + USB raw image
```

**Custom installer image** (for `talosctl upgrade`):
```
ghcr.io/schwankner/custom-installer-jp7:v1.14.7-6.18.65-nvgpu39.2.1-jp7-2
```

r36 nodes use the repository `custom-installer`
(`ghcr.io/schwankner/custom-installer:v1.14.7-6.18.65-nvgpu5.13.0-drm-noshim`). Both lines are built from the
same release run, see [docs/jetpack7.md](docs/jetpack7.md).

> **Talos ≥ 1.14:** `ghcr.io/siderolabs/installer` is no longer published — released installers
> are served by the [Image Factory](https://factory.talos.dev), which cannot take a custom kernel.
> The build therefore uses `ghcr.io/siderolabs/installer-base` as the installer base and lets the
> imager add the custom-signed kernel, which is the same default Talos' own imager uses since 1.11.
> The v1alpha1 fields `.machine.kernel`, `.machine.install` and `.machine.files` used in
> `manifests/talos/` are deprecated in 1.14 in favour of `KernelModuleConfig`,
> `UnattendedInstallConfig` and `EtcFileConfig` documents, but still work unchanged; migrating them
> is tracked separately.

> **Upgrading from Talos v1.14.4 or older (Bug 25):** `kexec_file_load` fails on Jetson Orin, and
> Talos up to v1.14.4 then reverts the upgrade to the previous image while `talosctl upgrade` still
> reports success. Talos v1.14.5 and newer skip kexec in that case, but the reboot is run by the
> version that is installed, so an upgrade *from* an older version still needs kexec disabled.
> `manifests/talos/machine-patch.yaml` (and `machine-patch-r36.yaml`) sets `kernel.kexec_load_disabled: "1"`. On a node installed
> before that change, apply it once (no reboot needed):
> `talosctl patch machineconfig -n <jetson-ip> --patch '{"machine":{"sysctls":{"kernel.kexec_load_disabled":"1"}}}'`,
> or pass `--reboot-mode powercycle` to `talosctl upgrade`. Verify every upgrade with
> `talosctl get extensions`. Details in
> [BUGS.md](BUGS.md#bug-25--talosctl-upgrade-boots-the-old-uki-because-a-failed-kexec-reverts-the-boot-entry-reports-success-anyway).

---

## Building the two lines

`JETPACK` selects the build line: `r39` (default) builds the nvgpu driver from NVIDIA's own r39.2.1 sources (package `nvidia-tegra-nvgpu-r39/`, CUDA 13), `r36` the OE4T r36.5 one (package `nvidia-tegra-nvgpu/`). Status, differences and run history: [docs/jetpack7.md](docs/jetpack7.md).

```bash
# CI: a release (tag push / auto-tag) builds both lines; "Build USB Image" → jetpack = both | r36 | r39
# local: make build-extensions            (r39)
#        JETPACK=r36 make build-extensions
```

The r39 installer is published as `custom-installer-jp7`; r36 stays `custom-installer`. The r39 line builds the nvgpu extension and a firmware extension (`scripts/build-r39-firmware.sh`, from the `nvidia-l4t-firmware` deb), adds the siderolabs `glibc` extension (needed by NVIDIA's CDI hooks, see [docs/jetpack7.md](docs/jetpack7.md#the-clean-path-on-hardware-glibc-extension--toolkit-container-test-2026-12-04); `scripts/common.sh` takes its ref and digest for the current Talos version from Image Factory), and uses `manifests/gpu/cdi-setup.yaml` instead of `cdi-setup-r36.yaml`. As on r36, the userspace libraries are downloaded on the node by the CDI setup's init container, from NVIDIA's apt repository: for r39 they are in the **`som`** component (`https://repo.download.nvidia.com/jetson/som`, dist `r39.2`; there is no `t234` component), version and SHA-256 pinned in the manifest, about 26 MB. `scripts/check-r39-userspace.sh` (workflow "Check r39 userspace", also weekly) runs that very script and verifies the library closure.

Running r39 on a node: the board's QSPI can stay on r36.5 firmware or be flashed to Jetson Linux r39 firmware (NVIDIA's BSP; for the standard reComputer J401 Seeed's `recomputer-orin-j401` config, which for r39.2.2 needs a rebuilt DTB, see [Flashing the board](docs/jetpack7.md#flashing-the-board-jetpack-7-firmware); use `l4t_initrd_flash.sh --qspi-only`, otherwise the tool also writes the NVMe), upgrade to the r39 installer image, apply the r39 CDI manifest. The flash is optional: on both the Orin NX and the AGX Orin the r39 image also ran on r36.5 firmware, see [Two driver lines](#two-driver-lines-r36-jetpack-6-and-r39-jetpack-72). Tested on an Orin NX 16 GB (reComputer J401) and an AGX Orin 64 GB devkit: CUDA 13 driver (`cuInit` ok), llama.cpp, Ollama and vLLM on the GPU, load tests without errors; details and the pitfalls I hit in [docs/jetpack7.md](docs/jetpack7.md).

---

## Versions

| Component | Version |
|---|---|
| Talos Linux | v1.14.7 |
| Kubernetes | v1.37.1 |
| Linux kernel | 6.18.65-talos |
| nvidia-tegra-nvgpu extension | 39.2.1-jp7-2 (r39, default), 5.13.0-drm-noshim (r36) |
| JetPack libs (userspace) | r39.2.1 (r39), r36.5.0 (r36) |
| Ollama | 0.20.5 |

---

## Supported modules

| Module | Status |
|---|---|
| Jetson AGX Orin 64 GB | Tested (r36 and r39) |
| Jetson AGX Orin 32 GB / Industrial | Supported (same T234 SoC / GA10B GPU) |
| Jetson Orin NX 16 GB | Tested (r36 and r39) |
| Jetson Orin NX 8 GB | Supported |
| Jetson Orin Nano 8 GB | Supported |
| Jetson Orin Nano 4 GB | Supported |
| Xavier / TX2 / Nano (classic) | Not supported (different GPU architecture) |

All Orin modules use the same T234 SoC with GA10B Ampere GPU and boot via UEFI.
A single USB image works for all variants.

---

## Troubleshooting

### GPU not detected in Ollama (`library=cpu`)

Check if the DRM render node exists:
```bash
talosctl list /dev/dri --nodes <jetson-ip>
# Expected: card0  renderD128
```

If `renderD128` is missing, `tegra_drm` failed to load. Check dmesg:
```bash
talosctl dmesg --nodes <jetson-ip> | grep -i "tegra.drm\|host1x"
```

### CDI injection fails (`not a device node`, r36 line)

Ensure `/dev/nvhost-ctrl` is not a symlink in the CDI spec. The CDI setup handles this
automatically — if the error persists, restart the `nvidia-cdi-setup` DaemonSet:
```bash
kubectl rollout restart daemonset/nvidia-cdi-setup -n nvidia-system
```

### Low throughput (~30-35 tok/s instead of ~65 tok/s)

Power mode not applied. Deploy the power-mode DaemonSet:
```bash
kubectl apply -f manifests/gpu/power-mode.yaml
kubectl logs -n nvidia-system -l app=jetson-power-mode | grep "cur_freq"
# Expected: GPU cur_freq=918000000 Hz
```

Right after an upgrade or reboot the first measurement can still be low: the r39 `nvgpu` creates its devfreq node
only at the first GPU use, and the power-mode DaemonSet sets the clock only after that (log line
`GPU devfreq appeared, capped at ...`). Send one short warm-up request, wait about 30 s, then measure.

On Linux 7.2 and newer (Talos 1.15) also check the platform: `talosctl read /sys/devices/soc0/revision --nodes <jetson-ip>`
must print `Silicon A01`. `Asim QT` means the kernel lacks the platform fix and the GPU runs about 7x slower
(`BUGS.md`, Bug 28).

### `cuInit` returns 801 (CUDA_ERROR_NOT_SUPPORTED)

This was the root cause before the DRM fix was applied. With the current extensions, this should
not occur. Verify the correct extension is loaded:
```bash
talosctl get extensions --nodes <jetson-ip> | grep nvgpu
# Expected: nvidia-tegra-nvgpu  39.2.1-jp7-2-6.18.65-talos   (r36: 5.13.0-drm-noshim-6.18.65-talos)
```

### Failed GPU pods after a reboot (`UnexpectedAdmissionError`, `NodeShutdown`)

After `talosctl reboot` the GPU workload's namespace can hold a few failed pods. Two different things
cause them:

- `NodeShutdown`: while the node shuts down, the ReplicaSet keeps creating replacement pods and the
  kubelet rejects each one. These pods never ran.
- `UnexpectedAdmissionError` (`Allocate failed due to no healthy devices present`): the kubelet
  admitted the GPU pod before the device plugin had registered `nvidia.com/gpu` again. The ReplicaSet
  replaces it, and the next pod starts on the GPU.

The GPU DaemonSets (`device-plugin`, `container-toolkit`, `cdi-setup`, `power-mode`) use `hostNetwork`
and no service account token, so they do not wait for the CNI or the API server after a boot. With the
own r36 plugin on an AGX Orin this cut the time between the first rejected GPU pod and the plugin
registration from 36 s to 2 s, and usually only one pod was rejected. With NVIDIA's plugin (r39) the
kubelet admitted the GPU pods about 25 s before the node pods started; the ReplicaSet created 23 pods
until one was admitted, about 30 s in all (docs/jetpack7.md). The failed pods are harmless; to remove
them:
```bash
kubectl delete pods -n <namespace> --field-selector=status.phase=Failed
```

### AGX Orin: black screen and no network at boot

Seen on an AGX Orin 64 GB devkit with UEFI 36.5.0 and a Dell 5K-wide ultrawide monitor on
DisplayPort: about 6 s after UEFI starts, TrustZone logs `RAS Uncorrectable Error in IOB ... CBB
Interface Error, ADDR = 0x...13800800` (the T234 display controller) and powers the CPU off. The board
never reaches Talos, so there is no picture and no network. Without the monitor the board boots
normally. I have not tested this monitor with the r39 UEFI (39.2.0) yet.

To see why an AGX Orin devkit does not boot, use its micro-USB debug port (it shows up as
`Tegra On-Platform Operator`, 0955:7045, with four `ttyACM` ports) from an x86-64 Linux host with the
Jetson Linux BSP:
```bash
# MB1 prints plain text on the first port; after MB1 the stream is the muxed TCU protocol
sudo Linux_for_Tegra/tools/demuxer/nv_tcu_demuxer -d /dev/ttyACMn -s ./console -t
# Reset, power and recovery mode without touching the board
sudo Linux_for_Tegra/tools/board_automation/boardctl -t topo reset      # or: recovery, status
```
`console/CCPLEX0.txt` then holds MB2, UEFI and the kernel log, `console/TZ.txt` the TrustZone log. The
`ttyACM` numbers change on every power cycle; `/dev/serial/by-id/` is stable.

---

## Related projects

- [siderolabs/pkgs](https://github.com/siderolabs/pkgs) — Talos kernel and system extension framework
- [gitlab.com/nvidia/nv-tegra](https://gitlab.com/nvidia/nv-tegra) — NVIDIA's own Jetson kernel sources (r39 line)
- [OE4T/linux-nv-oot](https://github.com/OE4T/linux-nv-oot) — NVIDIA out-of-tree drivers for Tegra (r36 line)
- [OE4T/linux-nvgpu](https://github.com/OE4T/linux-nvgpu) — NVIDIA GPU driver for Tegra (r36 line)

---

## License

MPL 2.0. See [LICENSE](LICENSE).

NVIDIA kernel modules are built from NVIDIA's open-source repositories (r39) and the OE4T forks (r36) and distributed in object form
under the terms of the GPU License Agreement (GLA).
