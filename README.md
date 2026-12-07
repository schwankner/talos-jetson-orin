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

Tested on **Jetson Orin NX 16 GB** (reComputer J4012) and **Jetson AGX Orin 64 GB** (devkit, P3701-0005),
both on Jetson Linux r39.2.2 firmware. All layers on the GPU (CUDA 13.2 driver), MAXN power mode, one request:

| Board | qwen2.5:0.5b | qwen3:4b | qwen3.6:35b | gemma4:31b | Qwen4-35B-A3B |
|---|---|---|---|---|---|
| Orin NX 16 GB (GPU 918 MHz) | **66.0 tok/s** | **16.6 tok/s** | — | — | **22.2 tok/s** (llama.cpp, 1-bit) |
| AGX Orin 64 GB (GPU 1300.5 MHz) | **144.5 tok/s** | **37.6 tok/s** | **25.7 tok/s** | **7.2 tok/s** | **47.9 tok/s** (vLLM, INT4) |

The first four models run on Ollama 0.20.5 (200 tokens). Qwen4 shows the fastest setup per board, with MTP
speculative decoding (256 tokens); all variants are in [Benchmarks: Qwen4-35B-A3B](#benchmarks-qwen4-35b-a3b).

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

For Kubernetes GPU access, NVIDIA's own device plugin (Tegra CSV mode) and NVIDIA's CDI hook
(Container Device Interface) inject:
- All `/dev/nvgpu/igpu0/*` character devices
- `/dev/dri/renderD128` (DRM render node)
- JetPack userspace libraries (`libcuda.so`, `libnvrm_gpu.so`, etc.) from NVIDIA's APT

No `privileged: true`, no manual `/dev` bind-mounts in pod specs.

---

## JetPack 7.2 (Jetson Linux r39)

The image uses **JetPack 7.2** (Jetson Linux r39.2.x, CUDA 13.2). The
[r39.2.1 Developer Guide](https://docs.nvidia.com/jetson/archives/r39.2.1/DeveloperGuide/) lists AGX Orin,
Orin NX and Orin Nano next to Thor. NVIDIA's support covers its own BSP kernel, not Talos. This project
builds the GPU modules from NVIDIA's own `jetson_39.2.1` sources for the Talos kernel (6.18).

- **Firmware:** the board needs the Jetson Linux r39.2.2 QSPI firmware, see [Requirements](#requirements).
- **CUDA 12 apps run too.** For example Ollama's `cuda_jetpack6` backend runs on the r39 driver.

---

## Requirements

- Jetson Orin module (AGX Orin, Orin NX 16/8 GB, Orin Nano 8/4 GB)
- Jetson Linux **r39.2.2** (JetPack 7.2) QSPI firmware on the board. Flash it with NVIDIA's BSP and
  `l4t_initrd_flash.sh --qspi-only` (without `--qspi-only` the tool also writes the NVMe). For the reComputer
  J401, Seeed's `recomputer-orin-j401` config needs a rebuilt DTB, see
  [Flashing the board](docs/jetpack7.md#flashing-the-board-jetpack-7-firmware).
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

---

## Architecture

### System extension: nvidia-tegra-nvgpu

Built from NVIDIA's out-of-tree sources and installed as a Talos system extension: NVIDIA's
`jetson_39.2.1` repositories on gitlab.com/nvidia/nv-tegra (`linux-nvgpu`, `linux-nv-oot`, `linux-hwpm`).

Key insight: the Talos mainline kernel ships `tegra-drm.ko` built against the **vanilla upstream
`host1x` ABI**. NVIDIA's out-of-tree `host1x.ko` has extensive GA10B syncpoint changes that break
symbol compatibility. When it is loaded first, the vanilla `tegra-drm.ko` fails to load
(`Unknown symbol host1x_job_alloc, err -22`), so `/dev/dri/renderD128` never exists and
`cuInit` returns `801 = CUDA_ERROR_NOT_SUPPORTED`.

The fix: build `tegra-drm.ko` from the **same source tree** as `host1x.ko`. They share the same
ABI — the module loads, the DRM render node appears, CUDA works. `tegra-drm` is built headless,
without its display code: the Orin display is driven by nvdisplay, not by tegra-drm.

### CDI (Container Device Interface)

Three DaemonSets in `nvidia-system`, two of them NVIDIA's own images:

1. `nvidia-cdi-setup` ([`cdi-setup.yaml`](manifests/gpu/cdi-setup.yaml)) builds the driver root
   `/var/lib/nvidia-tegra-csvroot`. It unpacks six pinned debs of Jetson Linux 39.2.1 from NVIDIA's
   APT (`som` component, about 190 MB download, about 540 MB on disk, once per version). NVIDIA's
   CSV files come with them, and NVIDIA's `nv-load-gpu-libs.sh` writes `l4t.csv` as on JetPack.
   The DaemonSet also opens the GPU device nodes for the containers.
2. `nvidia-container-toolkit` ([`container-toolkit.yaml`](manifests/gpu/container-toolkit.yaml)):
   NVIDIA's toolkit image v1.20.2, only used to install `nvidia-cdi-hook` to `/var/lib/nvidia/toolkit`.
   The hook needs the `glibc` extension. It is part of the image since `39.2.1-jp7-3`.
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

After changing `cdi-setup.yaml`, restart the DaemonSet with
`kubectl -n nvidia-system rollout restart ds/nvidia-cdi-setup`. `kubectl apply` alone only updates the
ConfigMap, and the running pod keeps its old scripts. GPU pods that started before the new spec was
written keep the old injection until they are recreated.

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
ghcr.io/schwankner/custom-installer-jp7:v1.14.7-6.18.65-nvgpu39.2.1-jp7-3
```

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
> `manifests/talos/machine-patch.yaml` sets `kernel.kexec_load_disabled: "1"`. On a node installed
> before that change, apply it once (no reboot needed):
> `talosctl patch machineconfig -n <jetson-ip> --patch '{"machine":{"sysctls":{"kernel.kexec_load_disabled":"1"}}}'`,
> or pass `--reboot-mode powercycle` to `talosctl upgrade`. Verify every upgrade with
> `talosctl get extensions`. Details in
> [BUGS.md](BUGS.md#bug-25--talosctl-upgrade-boots-the-old-uki-because-a-failed-kexec-reverts-the-boot-entry-reports-success-anyway).

---

## Build details

The nvgpu driver is built from NVIDIA's own r39.2.1 sources (package `nvidia-tegra-nvgpu-r39/`, CUDA 13).
Status and run history: [docs/jetpack7.md](docs/jetpack7.md).

```bash
# CI: a release (tag push / auto-tag) builds the image; "Build USB Image" builds it by hand
# local: make build-extensions
```

The installer is published as `custom-installer-jp7`. The build makes the nvgpu extension and a firmware extension (`scripts/build-r39-firmware.sh`, from the `nvidia-l4t-firmware` deb) and adds the siderolabs `glibc` extension (needed by NVIDIA's CDI hooks, see [docs/jetpack7.md](docs/jetpack7.md#the-clean-path-on-hardware-glibc-extension--toolkit-container-test-2026-12-04); `scripts/common.sh` takes its ref and digest for the current Talos version from Image Factory). The userspace libraries are downloaded on the node by the init container of `manifests/gpu/cdi-setup.yaml`, from the **`som`** component of NVIDIA's apt repository (`https://repo.download.nvidia.com/jetson/som`, dist `r39.2`; there is no `t234` component), version and SHA-256 pinned in the manifest. `scripts/check-r39-userspace.sh` (workflow "Check r39 userspace", also weekly) runs that very script and verifies the library closure.

Tested on an Orin NX 16 GB (reComputer J401) and an AGX Orin 64 GB devkit: CUDA 13 driver (`cuInit` ok), llama.cpp, Ollama and vLLM on the GPU, load tests without errors; details and the pitfalls I hit in [docs/jetpack7.md](docs/jetpack7.md).

---

## Versions

| Component | Version |
|---|---|
| Talos Linux | v1.14.7 |
| Kubernetes | v1.37.1 |
| Linux kernel | 6.18.65-talos |
| nvidia-tegra-nvgpu extension | 39.2.1-jp7-3 |
| JetPack libs (userspace) | r39.2.1 |
| Ollama | 0.20.5 |

---

## Supported modules

| Module | Status |
|---|---|
| Jetson AGX Orin 64 GB | Tested |
| Jetson AGX Orin 32 GB / Industrial | Supported (same T234 SoC / GA10B GPU) |
| Jetson Orin NX 16 GB | Tested |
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
# Expected: nvidia-tegra-nvgpu  39.2.1-jp7-3-6.18.65-talos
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
and no service account token, so they do not wait for the CNI or the API server after a boot. Still, on
an AGX Orin the kubelet admitted the GPU pods about 25 s before the node pods started; the ReplicaSet
created 23 pods until one was admitted, about 30 s in all (docs/jetpack7.md).

The same error can show up once on the **first** rollout of the GPU manifests, and after `cdi-setup.yaml`
moves to a new Jetson Linux release. `cdi-setup` first has to download the driver root. Until it is done,
the device plugin cannot load NVML and does not register the GPU. Then it recovers by itself.

The failed pods are harmless; to remove them:
```bash
kubectl delete pods -n <namespace> --field-selector=status.phase=Failed
```

### AGX Orin: black screen and no network at boot

Seen on an AGX Orin 64 GB devkit with older UEFI firmware and a Dell 5K-wide ultrawide monitor on
DisplayPort: about 6 s after UEFI starts, TrustZone logs `RAS Uncorrectable Error in IOB ... CBB
Interface Error, ADDR = 0x...13800800` (the T234 display controller) and powers the CPU off. The board
never reaches Talos, so there is no picture and no network. Without the monitor the board boots
normally. I have not tested this monitor with the r39.2.2 UEFI yet.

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

## Benchmarks: Qwen4-35B-A3B

Measured 2026-12-06 with this image, MAXN and NVIDIA's device plugin. Decode speed for 256 tokens, mean of three
prompts; "4 parallel" is the total of four requests at once. All variants and the method are in
[docs/jetpack7.md](docs/jetpack7.md).

### AGX Orin 64 GB

| Setup | 1 request | 4 parallel |
|---|---|---|
| **vLLM**, [AutoRound INT4](https://huggingface.co/ultimaterex/Qwen4-35B-A3B-W4A16-AutoRound), MTP 1 draft token, PLE table in GPU memory | **47.9 tok/s** | **123.9 tok/s** |
| vLLM, AutoRound INT4, MTP 1 draft token, PLE table on disk | 46.1 tok/s | 118.7 tok/s |
| vLLM, AutoRound INT4, no MTP | 36.9 tok/s | 102.1 tok/s |
| vLLM, Merlin quant (dense layers bf16), MTP 1 draft token | 35.3 tok/s | 81.0 tok/s |
| Ollama 0.40.21, `qwen4:latest` Q4_K_M (uses MTP by default), `OLLAMA_NUM_PARALLEL=4` | 34.0 tok/s | 60.4 tok/s |
| Ollama 0.40.21, `qwen4:latest` Q4_K_M, `OLLAMA_NUM_PARALLEL=1` | 34.6 tok/s | 30.1 tok/s |

What made vLLM fast: a quant with every Linear layer in INT4 (the Orin is limited by memory bandwidth)
and MTP speculative decoding with one draft token (2 or 3 were slower). The first row is
[`manifests/vllm/vllm-agx.yaml`](manifests/vllm/vllm-agx.yaml).

### Orin NX 16 GB

Only unsloth's 1- and 2-bit GGUFs fit, with the 11.5 GB engram (n-gram table) read from the NVMe on demand.
vLLM's 4-bit weights alone are too big.

| Setup | 1 request | 4 parallel |
|---|---|---|
| **llama.cpp**, [UD-IQ1_M](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF), MTP 1 draft token | **22.2 tok/s** | **37.7 tok/s** |
| llama.cpp, UD-IQ1_M, no MTP | 13.8 tok/s | 40.5 tok/s |
| llama.cpp, UD-IQ2_XXS, MTP 1 draft token | 21.0 tok/s | out of memory |
| llama.cpp, UD-IQ2_XXS, no MTP | 13.3 tok/s | 38.3 tok/s |
| Ollama 0.40.21, UD-IQ1_M imported | out of memory (loads the engram into RAM) | |

The NX's GPU is at 99 % load here, so the 1-bit and 2-bit quants are equally fast. The first row is
[`manifests/llama/llama-nx.yaml`](manifests/llama/llama-nx.yaml).

---

## Related projects

- [siderolabs/pkgs](https://github.com/siderolabs/pkgs) — Talos kernel and system extension framework
- [gitlab.com/nvidia/nv-tegra](https://gitlab.com/nvidia/nv-tegra) — NVIDIA's own Jetson kernel sources
- [NVIDIA/k8s-device-plugin](https://github.com/NVIDIA/k8s-device-plugin) and [NVIDIA/nvidia-container-toolkit](https://github.com/NVIDIA/nvidia-container-toolkit) — GPU access in Kubernetes

---

## License

MPL 2.0. See [LICENSE](LICENSE).

NVIDIA kernel modules are built from NVIDIA's open-source repositories and distributed in object form
under the terms of the GPU License Agreement (GLA).
