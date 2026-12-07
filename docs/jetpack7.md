# JetPack 7.2 (Jetson Linux r39 / CUDA 13) on Orin — the build line

r39 is the only build line. It was the default from 2026-11-25; the JetPack 6 line (r36) was dropped after the
switch to NVIDIA's device plugin (decision 2026-12-04). r39 builds the GPU driver from NVIDIA's own r39.2.1 sources
and uses the r39 userspace, which provides the CUDA 13 driver libraries. The last r36 images stay in the registry
(`custom-installer:<talos>-<kernel>-nvgpu5.13.0-drm-noshim`); they are not built any more.

**Status (first test).** Tested on an Orin NX 16 GB (Seeed reComputer J401) with Talos v1.14.2 / kernel 6.18.54: the board's
QSPI flashed to r39.2.0, all modules load, `cuInit` succeeds, llama.cpp (a CUDA 12.6 container image) runs on the
GPU at about 22 tok/s generation for an 8B MoE model, a 2-hour mixed-prompt load test ran without errors or
kernel faults, and the node cold-booted cleanly after a power loss. CUDA 13 *container* images were not tried.

## What is different from r36

For reference, the dropped r36 line next to r39:

| | r36 (dropped) | r39 |
|---|---|---|
| nvgpu package | `nvidia-tegra-nvgpu/` (OE4T `patches-r36.5`) | `nvidia-tegra-nvgpu-r39/` (NVIDIA gitlab, tag `jetson_39.2.1`) |
| Installer image | `custom-installer:<talos>-<kernel>-nvgpu5.13.0-drm-noshim` | `custom-installer-jp7:<talos>-<kernel>-nvgpu39.2.1-jp7-3` |
| Extension tag | `5.13.0-drm-noshim-<kernel>-talos` | `39.2.1-jp7-3-<kernel>-talos` |
| Machine config patch | `manifests/talos/machine-patch-r36.yaml` | `manifests/talos/machine-patch.yaml` |
| Firmware extension | `nvidia-firmware-ext:v5` (r36 apt, component `t234`) | `nvidia-firmware-ext:r39-v2` (`scripts/build-r39-firmware.sh`) |
| Userspace libraries | downloaded on the node (`t234` apt) | downloaded on the node (`som` apt, `manifests/gpu/cdi-setup.yaml`) |
| Board firmware (QSPI) | JetPack 6 (also ran on r39.2.0) | JetPack 7 (r39.2.2, earlier r39.2.0) or JetPack 6 (r36.5); all tested on Orin NX and AGX Orin, see [Firmware and image combinations](#firmware-and-image-combinations) |

The r39 build makes the kernel, the in-tree modules (`kernel-modules-clang`) and the base installer
(`custom-installer:<talos>-<kernel>`) itself. Before, the r36 build made them and r39 reused them.

## Using it

```bash
# CI: a release (tag push, or the auto-tag dispatch after a Talos bump) builds the image;
#     "Build USB Image" and "Build Extensions" run it by hand.
# local: make build-extensions
```

The installer goes to its own repository, `custom-installer-jp7`. The old r36 installers stay in
`custom-installer`, so an r36 node is never moved to r39 by accident.

Besides the compound tag (`<talos>-<kernel>-nvgpu<nvgpu>`) every full installer also gets the plain Talos version as an
alias tag in its own repository, for example `custom-installer-jp7:v1.14.2`. Upgrade controllers such as
[tuppr](https://github.com/home-operations/tuppr) take the node's current install image, swap the tag for the target
Talos version and verify the node against that version, so a node can follow the r39 builds with
`image: ghcr.io/<owner>/custom-installer-jp7:<talos>`. The alias is mutable (the latest
build of that Talos version); the compound tag stays the build's identity.

On the node: install the r39 installer image with `manifests/talos/machine-patch.yaml` and apply
`manifests/gpu/cdi-setup.yaml`. Flashing the board's QSPI (below) is optional: the r39 image also runs on r36.5
firmware. The machine config's kernel module list for r39 is, in this order: `ivc_ext`, `tegra_hv`, `host1x`, `host1x_nvhost`, `host1x_fence`, `nvhwpm`, `tegra_drm`,
`nvmap`, `mc_utils`, `nvgpu`, `governor_pod_scaling` (the `modprobe.d` softdeps in the extension also make
`modprobe` pull the dependencies in).

## Sources and pins

The r39 sources are not on OE4T (it has no r39 branch of `linux-nvgpu`, and `linux-nv-oot` only has r38.x
branches for Thor). They come from NVIDIA's gitlab; use the commit SHA, not the tag object SHA, in tarball URLs.

| Repo (`gitlab.com/nvidia/nv-tegra/...`) | `jetson_39.2.1` (used) | `jetson_39.2.0` (fallback) |
|---|---|---|
| `linux-nv-oot` | `e71bacb7c611f880c5f341263967f13de54de3a9` | `2385c9c5cb99c44636cb5b738bfad5572b38386b` |
| `linux-hwpm` | `80b966b1bdc20f896cc9625a84708cbbe4638e38` | `80b966b1bdc20f896cc9625a84708cbbe4638e38` |
| `tegra/kernel-src/linux-nvgpu` | `fc23d33512d3bf1361b201e31406c47762102429` | `74a58d0f4dc6f0a1e6137cb0be9b95599cdb1fd6` |

r39.2.1 over r39.2.0: the `nvgpu` source is the same, and `linux-nv-oot` has one commit with three nvmap
out-of-bounds fixes (offset/length checks in `nvmap_handle.c` and `nvmap_ioctl.c`). The GPU, host1x and memory
controller device-tree nodes are the same in both, so r39.2.1 modules run on r39.2.0 firmware. To fall back,
replace the three URLs and checksums in `nvidia-tegra-nvgpu-r39/pkg.yaml`.

## What the r39 package needs beyond r36 (all in `nvidia-tegra-nvgpu-r39/`)

- `CONFIG_DRM_TEGRA_HAVE_DISPLAY` and `CONFIG_HOST1X_HAVE_SYNCPT_BASE`, both as `-D` flags and as exported make
  variables (the modules are built per directory, so the top-level Kconfig is not seen; without the first one
  `host1x/dev.c` misses a struct field, without the second modpost reports `tegra_mipi_driver` as undefined).
- Two extra modules: `tegra_hv` and `ivc_ext`. NVIDIA's kernel has these symbols built in; the Talos kernel does
  not. Both stay inert on bare metal.
- tegra-drm without its display code: `CONFIG_DRM_TEGRA_HAVE_DISPLAY` is cleared for that one directory (make
  variable and `-D` flag), so `dc`, `hub`, `sor` and the other display objects are not built. The Orin display is
  driven by nvdisplay, not by tegra-drm; the flag only guards tegra-drm internals and one host1x prototype, so
  host1x keeps it. That display code also does not build on Linux 7.3 (since `39.2.1-jp7-headless`).
- `patches/nvidia-oot/0001-tegra-drm-headless-no-fbdev.patch` (same idea as the r36 patch: no fbdev emulation)
  and `0002-nvmap-ivc-stubs-without-sciipc.patch` (nvmap calls IVC functions that need NvSciIpc, which is not
  built; no-op stubs, no inter-VM sharing). `CONFIG_*_SCIIPC` is off.
- `KBUILD_MODPOST_WARN=1` plus an own final unresolved-symbol check (cross-module `nvhost_*` references resolve
  only once all modules are built), and `llvm-strip --strip-debug` before signing (`nvgpu.ko` is 12 MB instead
  of 414 MB).

## Userspace and firmware

r39 has no `t234` apt component. The Orin packages are in the **`som`** component:
`https://repo.download.nvidia.com/jetson/som`, dist `r39.2`. `manifests/gpu/cdi-setup.yaml` downloads three
debs (`nvidia-l4t-core`, `nvidia-l4t-cuda-nvgpu`, `nvidia-l4t-cuda`, 26 MB, version and SHA-256 pinned in the
script) once per version and installs the closure of `libcuda.so.1` into `/var/lib/nvidia-tegra-libs/tegra`.
It also takes `libnvidia-ptxjitcompiler` from the `cuda-compat-13-2` package of the **`common`** component (88 MB
download, 32 MB kept). Three things that are easy to miss:

- `libcuda` `dlopen()`s `libnvcucompat.so` and `libnvcuextend.so` at `cuInit` (they are not in its `DT_NEEDED`
  list; both are in `nvidia-l4t-cuda`). Without `libnvcucompat.so`, `cuInit` returns 999 and nothing else is
  logged.
- `libnvidia-ptxjitcompiler` is not in the three debs above. (Correction, 2026-12-02: it is in the L4T deb
  `nvidia-l4t-3d-core` as `libnvidia-ptxjitcompiler.so.595.113`, 143 MB download; see "NVIDIA device plugin in
  Tegra CSV mode" below. The earlier note "not in any L4T deb" was wrong.) `libcuda` loads it for every kernel that has no native code
  for the GPU (sm_87), which includes the CUDA 13 build of Ollama and the PyTorch and vLLM wheels (they carry
  sm_80 code and PTX). Without it the first kernel aborts with `CUDA error: PTX JIT compiler library not
  found`, although GPU discovery succeeded and all layers were offloaded. The manifest installs it from
  `cuda-compat-13-2` (version 595.71.05, the newest 595.x in the repository; the JetPack 7.2 driver is 595.78 and
  the difference caused no problem) and uses only that one file, never that package's own `libcuda`. Tested on
  an Orin NX 16 GB (Talos v1.14.2): stock Ollama v0.40.2 (`cuda_v13`) with `qwen2.5:0.5b` and `qwen3:4b` runs
  100% on the GPU at 89 and 17.6 tok/s decode (`llama-bench` on the same files: 89.7 and 16.7 tok/s). llama.cpp
  builds with native sm_87 code do not need the library.
- The GA10B firmware must match the driver. With the r36 PMU firmware the r39 `nvgpu` does not boot the PMU
  (`pwr_falcon_exterrstat 0xbadf....`) and then dereferences NULL in its stall interrupt thread, which
  hard-resets the node on GPU power-on, with no panic record.
- The firmware extension puts the files in `/usr/lib/firmware/nvidia/ga10b`, NVIDIA's own layout; `nvgpu`
  requests `nvidia/ga10b/<file>` first. The kernel finds them on its default search path: since `39.2.1-jp7-2`
  (firmware extension `r39-v2`) the r39 line has no `firmware_class.path` on the kernel command line and the
  CDI setup no longer copies the firmware to `/var/fw-fresh` (tested on the Orin NX and the AGX Orin, Talos
  1.14.7, 2026-11-26). Older r39 images kept the copy and the redirect, which is how stale firmware could end up
  in front of the new one; the current r39 manifest deletes an old `/var/fw-fresh`.
- **GPU clock after boot.** The r39 `nvgpu` creates its devfreq node only at the first GPU use, and its default
  maximum is 1173 MHz (the Super clock). `manifests/gpu/power-mode.yaml` looks for the node every second and applies
  the power-mode cap (918 MHz in MAXN) as soon as it appears, so the GPU does not run above it. The cap used to come
  from the 60-second re-assert loop, which left up to a minute without it after the first GPU use. The log line is
  `GPU devfreq appeared, capped at ... Hz`.

`scripts/check-r39-userspace.sh` (workflow "Check r39 userspace", weekly and on changes) runs the manifest's own
download script and verifies the checksums and the library closure; `scripts/build-r39-firmware.sh` builds the
firmware extension.

### NVIDIA device plugin in Tegra CSV mode (test 2026-12-02)

Background: in siderolabs/extensions#1372 the maintainers asked whether the CSV approach of NVIDIA's own tools can
be reused instead of a custom CDI writer and device plugin. Test on the AGX Orin 64 GB (Talos v1.14.7, r39.2.2 QSPI
firmware, r39 libraries 39.2.1): **it works.**

How JetPack 7 itself does it (read from the r39.2.2 sample rootfs):
- `nvidia-l4t-init` ships `/etc/nvidia-container-runtime/host-files-for-container.d/devices.csv` (43 rows: 42
  device nodes and one directory) and `drivers.csv` (319 rows: 276 `lib` and 43 `sym`, all L4T libraries incl. `libnvcucompat.so`, `libnvcuextend.so`,
  `libnvidia-ptxjitcompiler.so.595.113`, `libnvidia-ml.so.1`). `libcuda` is not in it.
- At boot `/etc/systemd/nv-load-gpu-libs.sh` picks the nvgpu or OpenRM variant, links
  `/opt/nvidia/l4t-gpu-libs/<variant>/libcuda.so*`, writes `l4t.csv` with `libcuda.so.1.1` and
  `libcuda_instrumentation.so`, and restarts `nvidia-cdi-refresh.service` (`nvidia-ctk` in CSV mode).
- `libnvidia-ptxjitcompiler.so.595.113` and `libnvidia-rmapi-tegra.so.595.113` (needed by NVML) come from
  `nvidia-l4t-3d-core`; `libnvidia-ml.so.1` from `nvidia-l4t-nvml`.
- License: the `copyright` file of all six packages (`nvidia-l4t-core`, `-cuda`, `-cuda-nvgpu`, `-3d-core`, `-nvml`,
  `-init`) is the same "NVIDIA Driver License Agreement" (section 1.1(d): redistribution for use with OSI-licensed
  OS kernels, binaries unmodified, agreement given to each recipient). Single files can have their own `LICENSE.*`
  file, which applies instead: `LICENSE.libnvidia-rmapi-tegra` (`nvidia-l4t-3d-core`) and `LICENSE.libnvidia-ml`
  (`nvidia-l4t-nvml`) only contain a short `LicenseRef-NvidiaProprietary` notice. `libnvidia-ptxjitcompiler` has
  none.

Test setup (files in `~/.local/share/jetson-test/drafts/tegra-csv-test/`): a driver root
`/var/lib/nvidia-tegra-csvroot` in the JetPack layout (`usr/lib/aarch64-linux-gnu/nvidia/`,
`opt/nvidia/l4t-gpu-libs/nvgpu/`, the two CSV files from `nvidia-l4t-init` 39.2.2 and an `l4t.csv` like the one
JetPack writes), and `nvcr.io/nvidia/k8s-device-plugin:v0.20.2` with:

```
--device-discovery-strategy=tegra --device-list-strategy=cdi-cri --device-id-strategy=index
--driver-root=/var/lib/nvidia-tegra-csvroot --dev-root=/ --driver-root-ctr-path=/driver-root
--cdi-disable-hooks=all
```

Result: the plugin writes `/var/run/cdi/k8s.device-plugin.nvidia.com-gpu.json` (device `0`, 28 device nodes, all
library mounts, no hooks) and registers `nvidia.com/gpu`. A `python:3.12-slim` pod with `nvidia.com/gpu: 1`:
`driver 13020, devices 1, Orin, cc 8.7`, and a PTX kernel (sm_80 PTX, JIT to sm_87, 100 launches) gives correct
results with the L4T PTX JIT library.

Pitfalls found on the way:
- v0.20.2 only allows a CDI `--device-list-strategy` if it can `dlopen()` `libnvidia-ml.so.1` ("CDI
  --device-list-strategy options are only supported on NVML-based systems"). It searches only
  `usr/lib/aarch64-linux-gnu` etc. under the driver root, not the `nvidia/` subdirectory, so the test set
  `LD_LIBRARY_PATH=/driver-root/usr/lib/aarch64-linux-gnu/nvidia` in the plugin container (on JetPack the NVIDIA
  runtime injects the libraries). NVML needs `libnvidia-rmapi-tegra.so.595.113`.
- With the default `--device-id-strategy=uuid` the CDI spec fails: "failed to get device name: no names defined"
  (the pure CSV device has no UUID). `index` names it `0`.
- Renaming the resource in the config file is ignored ("Customizing the 'resources' field is not yet
  supported"), so the plugin always registers `nvidia.com/gpu`. With my own plugin also registered, the kubelet
  mixed both device lists and allocation failed ("not enough available devices"); only one plugin per node.
- `nvidia-cdi-hook` (from `nvidia-container-toolkit-base`) is dynamically linked against glibc and cannot run on
  the Talos host, so the test disabled all hooks. Without the create-symlinks and update-ldcache hooks, the test
  put regular files under the SONAMEs (`libcuda.so.1`, `libnvidia-ptxjitcompiler.so.1`) and set
  `LD_LIBRARY_PATH=/usr/lib/aarch64-linux-gnu/nvidia:/opt/nvidia/l4t-gpu-libs/nvgpu` in the test pod. On Talos
  the hooks would need the glibc that the `nvidia-container-toolkit` extensions ship.

Side finding: `libnvidia-ptxjitcompiler.so.595.71.05` from `cuda-compat-13-2` (what `cdi-setup.yaml` installs) and
`.so.595.113` from `nvidia-l4t-3d-core` have the same size (32,367,296 bytes) but different SHA-256 sums.

### Sharing the GPU between pods: time-slicing in Tegra mode (test 2026-12-04)

Background: issue #95 asks for a way to give the one Orin GPU to several pods. The own `jetson-device-plugin`
announces only one device. NVIDIA's plugin has time-slicing, and the source of v0.20.2 applies it in Tegra mode too
(`internal/rm/tegra_manager.go` calls `updateDeviceMapWithReplicas`, and `server.go` strips the replica suffix
before it looks up the CDI device, so every replica gets the same CDI device).

Test on the AGX Orin 64 GB (Talos v1.14.7, r39.2.2 firmware): the setup of the CSV test above, with this plugin
config instead of the resource rename:

```yaml
version: v1
sharing:
  timeSlicing:
    resources:
    - name: nvidia.com/gpu
      replicas: 2
```

Result: **it works.** The node shows `nvidia.com/gpu: 2`. Three pods with `nvidia.com/gpu: 1` each ran a CUDA
context for 45 s (PTX kernel, `cuLaunchKernel` in a loop, results checked):

| Pod | Start (UTC) | End (UTC) | Kernel launches | Results |
|---|---|---|---|---|
| share-a | 09:02:40 | 09:03:25 | 213,600 | OK |
| share-b | 09:02:40 | 09:03:25 | 213,700 | OK |
| share-c | 09:03:28 | 09:04:13 | 454,500 | OK |

share-a and share-b ran at the same time on the GPU. share-c stayed `Pending` ("Insufficient nvidia.com/gpu") and
started when the first two ended. Running alone, share-c got about as many launches (454,500) as share-a and
share-b together (427,300), so time-slicing splits the GPU without a big loss. There is no memory or compute
isolation between the pods.

Test files: `cudashare.py`, `sharepods.yaml` and `plugin-ts.yaml` in
`~/.local/share/jetson-test/drafts/tegra-csv-test/`. A reboot with time-slicing turned on is tested below.

Four replicas (test 2026-12-04, evening, with the final manifests of the next sections, `replicas: 4` in the
ConfigMap of `device-plugin.yaml`): the node showed `nvidia.com/gpu: 4`. Ollama held one replica (model
loaded, idle). Four test pods, 45 s each, no `LD_LIBRARY_PATH`:

| Pod | Start (UTC) | End (UTC) | Kernel launches | Results |
|---|---|---|---|---|
| share-a | 21:07:19 | 21:08:04 | 142,100 | OK |
| share-b | 21:07:19 | 21:08:04 | 142,000 | OK |
| share-c | 21:07:19 | 21:08:04 | 142,000 | OK |
| share-d | 21:08:07 | 21:08:52 | 455,500 | OK |

Three pods ran at the same time next to Ollama; share-d waited for a free replica. The three together got
426,100 launches, about as many as share-d alone. The GPU is split evenly between the pods.

Reboot with time-slicing on (test 2026-12-04, `replicas: 3`, `talosctl reboot`): the node was back after 2.5 min
with `nvidia.com/gpu: 3`. The plugin registered in the same second as the node came back. Ollama started on the
GPU; one Ollama pod was rejected with `UnexpectedAdmissionError` before that (the known race, see below), and
6 pods ended with `NodeShutdown` during the shutdown. Then two test pods ran next to Ollama at the same time
(214,700 launches each in 45 s, results OK); the third stayed `Pending` and ran alone afterwards (454,900, OK).
The config is back to the default (no sharing) afterwards.

### NVIDIA's CDI hooks on Talos (quick test 2026-12-04)

The tests above disabled all CDI hooks, so every GPU pod needed `LD_LIBRARY_PATH`. On JetPack the hooks do this
job: `create-symlinks` makes the SONAME links and `update-ldcache` adds the NVIDIA folders to the ld cache of the
container. The question was whether the hooks work on Talos when they get a glibc.

Setup on the AGX Orin, without a reboot and without a new image:

- `nvidia-cdi-hook` 1.19.1 from `nvidia-container-toolkit-base`, with glibc 2.41 (Debian trixie) next to it in
  `/var/lib/nvidia-hook`. `patchelf` points the binary at that glibc. The order matters for this Go binary:
  `--set-rpath` first, then `--set-interpreter`. Both in one call, or the other way round, gives a binary that
  crashes with a segmentation fault.
- Plugin flags as in the time-slicing test, but without `--cdi-disable-hooks=all` and with
  `--nvidia-cdi-hook-path=/var/lib/nvidia-hook/nvidia-cdi-hook`.
- Driver root with real symlinks for `libcuda.so.1` and `libnvidia-ptxjitcompiler.so.1`, as `sym` rows in the CSV
  files. No regular files under the SONAMEs any more.
- Test pods without `LD_LIBRARY_PATH`.

The CDI spec of the plugin then has four hooks: two `create-symlinks`, `enable-cuda-compat` and `update-ldcache`.
The first three ran on Talos without changes. `update-ldcache` failed:

```
error mounting host ldconfig: error reading host ldconfig: stat /sbin/ldconfig: no such file or directory
```

Since toolkit 1.18 the hook mounts the `ldconfig` of the **host** into the container and runs it there. The default path is
`/sbin/ldconfig`. The hook has an `--ldconfig-path` option, but the device plugin v0.20.2 has no flag for it (the
vendored `nvcdi.WithLdconfigPath` is not wired up). For the test I put the static `ldconfig` of glibc 2.41 in
`/var/lib/nvidia-hook` and added `--ldconfig-path /var/lib/nvidia-hook/ldconfig` to the generated spec by hand.

Result: **it works.** Three pods with `nvidia.com/gpu: 1` and 2 time-slicing replicas, no `LD_LIBRARY_PATH`:

| Pod | Start (UTC) | End (UTC) | Kernel launches | Results |
|---|---|---|---|---|
| hook-a | 11:08:44 | 11:09:14 | 143,200 | OK |
| hook-b | 11:08:44 | 11:09:14 | 143,200 | OK |
| hook-c | 11:09:16 | 11:09:46 | 304,100 | OK |

In the pods, `ldconfig -p` lists `libcuda.so.1`, `libnvidia-ptxjitcompiler.so.1`, `libnvidia-ml.so.1` and
`libnvidia-rmapi-tegra.so.595.113`. The SONAME links were made by the hook, and the PTX JIT works through them.

What a clean setup needs instead of the test hacks (first checked against the sources, then tested on hardware,
see the next section):

1. **glibc on the host:** the siderolabs `glibc` extension (`misc/glibc`, arm64, Talos >= 1.9). It installs
   glibc under `/usr/local` and links `/usr/lib/ld-linux-aarch64.so.1` and `/usr/bin/ldconfig`. On Talos `/lib`
   points to `usr/lib` and `/sbin` points to `usr/bin`. So the standard loader path `/lib/ld-linux-aarch64.so.1`
   and the hook's default `/sbin/ldconfig` both exist. No `patchelf`, and no ldconfig option in the plugin needed.
   The `/usr/local` prefix of this `ldconfig` does not matter, because the hook calls it with
   `-f /etc/ld.so.conf -C /etc/ld.so.cache` and writes the search paths of the container into a drop-in file.
2. **The hook binary on the host:** NVIDIA's toolkit container (`nvcr.io/nvidia/k8s/container-toolkit`)
   installs it, the same way the GPU Operator does on Talos (`toolkit.installDir=/var/lib/nvidia`, NRI mode,
   see the siderolabs `nvidia-container-toolkit` README). Up to toolkit v1.19.x the installer put a `#! /bin/sh`
   wrapper in front of `nvidia-cdi-hook`, and Talos has no shell. A siderolabs developer removed that wrapper
   upstream (commit `f39ece5`, "feat: drop `nvidia-cdi-hook` shell shim"). It is in v1.20.0 (2026-08-13) and
   later, so v1.20.x installs the real binary. The device plugin gets its path with `--nvidia-cdi-hook-path`
   or `NVIDIA_CDI_HOOK_PATH`.

Side effect seen in the test: with `--driver-root-ctr-path=/driver-root` the spec has a second
`create-symlinks` hook that makes the same links under `/driver-root` inside the container. It did no harm.

Test files: `~/.local/share/jetson-test/drafts/tegra-hook-test/`.

### The clean path on hardware: glibc extension + toolkit container (test 2026-12-04)

This test uses only NVIDIA's and siderolabs' parts for the hooks. No `patchelf`, no own glibc, no edits in the
generated CDI spec.

Image: I built an installer for the AGX Orin with the imager. It has the same extensions as before
(`kernel-modules-clang` 1.3.0, `nvidia-tegra-nvgpu` 39.2.1-jp7-2, `nvidia-firmware-ext` r39-v2) plus
`ghcr.io/siderolabs/glibc:2.44`. That is the glibc version siderolabs lists for Talos v1.14.7. For the test I
used the tag. The tag moves, though: Image Factory pins `2.44@sha256:3ae2390f...` for v1.14.7, while the tag
pointed to a newer build. (I first thought this digest was gone from ghcr. That error came from the registry
credentials in the imager, see the notes below.) The release build takes the pinned digest from Image Factory.
After the upgrade:

- `/usr/bin/ldconfig` -> `/usr/local/sbin/ldconfig`
- `/usr/lib/ld-linux-aarch64.so.1` -> `/usr/local/lib/ld-linux-aarch64.so.1`
- `/etc/ld.so.conf` contains `/usr/local/lib`
- GPU and Ollama work as before (CUDA, compute 8.7, 61.1 GiB). The `glibc` extension changes nothing for them.

Toolkit: `nvcr.io/nvidia/k8s/container-toolkit:v1.20.2` as a DaemonSet, only as installer:

```yaml
env:
- {name: NO_RUNTIME_CONFIG, value: "true"}        # do not touch the containerd config
- {name: TOOLKIT_INSTALL_DIR, value: /var/lib/nvidia}
- {name: NVIDIA_CONTAINER_RUNTIME_RUNTIMES, value: runc}
```

It installs to `/var/lib/nvidia/toolkit`. `nvidia-cdi-hook` there is the real binary (ELF, interpreter
`/lib/ld-linux-aarch64.so.1`), no shell wrapper. The other tools (`nvidia-ctk`, `nvidia-container-runtime`, ...)
still have `#! /bin/sh` wrappers, but the device plugin only needs the hook.

Device plugin: as in the quick test, but with `--nvidia-cdi-hook-path=/var/lib/nvidia/toolkit/nvidia-cdi-hook`.
The generated spec has the same four hooks, and `update-ldcache` has no `--ldconfig-path`. It finds
`/sbin/ldconfig` from the `glibc` extension.

Result: **it works.** Three pods with `nvidia.com/gpu: 1` and 2 time-slicing replicas, no `LD_LIBRARY_PATH`:

| Pod | Start (UTC) | End (UTC) | Kernel launches | Results |
|---|---|---|---|---|
| hook-a | 13:13:58 | 13:14:28 | 142,400 | OK |
| hook-b | 13:13:58 | 13:14:28 | 142,400 | OK |
| hook-c | 13:14:31 | 13:15:01 | 304,700 | OK |

`ldconfig -p` in the pods shows the same libraries as in the quick test.

So NVIDIA's device plugin with time-slicing runs on Talos with these parts:

- siderolabs `glibc` extension (in the image)
- NVIDIA toolkit container >= v1.20.0 (installs the hook)
- NVIDIA device plugin v0.20.2 in Tegra CSV mode

Own parts that are still needed: the L4T libraries on the host and the CSV driver root
(`/var/lib/nvidia-tegra-csvroot`).

More than 2 replicas and a reboot with time-slicing on are tested in the section "Sharing the GPU between pods" above.

Notes:

- `talosctl upgrade --image <repo>:<tag>@sha256:...` pulls the image but then fails with
  `installer image ... not found in containerd store`. The tag alone works.
- In the imager, my podman credentials for ghcr caused `BLOB_UNKNOWN` for the public base installer. Without
  credentials the private `kernel-modules-clang` extension was not found. I passed that extension as a local
  `tarballPath` (a flattened `podman export`) and ran the imager without credentials.

Test files: `~/.local/share/jetson-test/drafts/tegra-toolkit-test/`.

### NVIDIA's device plugin as the default (test 2026-12-04)

The r39 line now uses NVIDIA's tools for the GPU in Kubernetes. The own device plugin and the own CDI spec
are gone from this line. (They stayed for r36 at first; the r36 line was dropped afterwards.)

- `manifests/gpu/cdi-setup.yaml` builds the driver root `/var/lib/nvidia-tegra-csvroot` in the JetPack layout.
  It unpacks six debs of Jetson Linux 39.2.1 from NVIDIA's apt repository (version and SHA-256 pinned):
  `nvidia-l4t-core`, `-cuda`, `-cuda-nvgpu`, `-3d-core`, `-nvml` and `-init`. From `-init` it only takes
  NVIDIA's CSV files (`devices.csv`, `drivers.csv`) and NVIDIA's script `nv-load-gpu-libs.sh`. That script
  writes `l4t.csv` with the `libcuda` of the nvgpu variant, as it does at boot on JetPack. It writes to fixed
  paths, so the init container bind-mounts the new root's `/opt/nvidia` and CSV directory there while it runs.
  There is no own library list any more. The root is about 540 MB on disk (190 MB download), built once per
  version.
- `manifests/gpu/container-toolkit.yaml`: NVIDIA's toolkit v1.20.2, only as installer of `nvidia-cdi-hook`.
- `manifests/gpu/device-plugin.yaml`: NVIDIA's device plugin v0.20.2 in Tegra CSV mode, with a ConfigMap.
  By default the GPU is handed out once. Time-slicing is one commented block in the ConfigMap.
- Workloads only request `nvidia.com/gpu: 1`. The `cdi.k8s.io` annotations are gone.

The CSV files list some files that the six debs do not contain (GStreamer, MPS, Vulkan SC, V4L2 plugins, some
unversioned symlinks). The plugin logs a warning for each and skips them. It also warns that
`/etc/nv_tegra_release` is missing: it looks for this file on the host, not in the driver root, and Talos has
none. CUDA, NVML, Ollama and the PTX JIT do not need it.

I tested this on the AGX Orin first. The Orin NX uses the same image, the same six packages, the same CSV files
and the same GPU manifests. It was tested later with the `jp7-3` release, including `ollama-cdi.yaml` (see
[Release `v1.14.7-nvgpu39.2.1-jp7-3`](#release-v1147-nvgpu3921-jp7-3-on-the-agx-orin-and-the-orin-nx-test-2026-12-05)).

Test on the AGX Orin (Talos v1.14.7, image with `glibc` 2.44), applied with `kubectl apply` over the old setup:

- The old spec `/var/run/cdi/nvidia-jetson.yaml` and the old `/var/lib/nvidia-tegra-libs` were removed by the
  new `cdi-setup`.
- The plugin wrote `/var/run/cdi/k8s.device-plugin.nvidia.com-gpu.json` (device `0`, 28 device nodes,
  52 mounts, hooks `create-symlinks`, `enable-cuda-compat`, `update-ldcache`) and registered `nvidia.com/gpu: 1`.
- Ollama 0.20.5 found the GPU (`library=CUDA compute=8.7 driver=13.2`). In the pod, `ldconfig -p` lists
  `libcuda.so.1` from `/opt/nvidia/l4t-gpu-libs/nvgpu` and `libnvidia-ml.so.1`. No own `LD_LIBRARY_PATH`.

Ollama throughput (256 tokens, temperature 0, mean of 3 runs after a warm-up):

| Model | Own plugin (before) | NVIDIA's plugin | After reboot |
|---|---|---|---|
| qwen3:4b | 37.4 tok/s | 37.4 tok/s | 37.5 tok/s |
| qwen3.6:35b | 25.1 tok/s | 25.0 tok/s | 25.1 tok/s |

Reboot: the node came back schedulable with `nvidia.com/gpu: 1`. The `cdi-setup` init container skipped the
build (`already present`), the plugin registered one second after its container started. The first Ollama
pods after the reboot still fail with `UnexpectedAdmissionError`: the kubelet admits them before any node pod
runs (the failed pods were created 15:39:02 to 15:39:17, the GPU pods started 15:39:26 to 15:39:31). This is
the known race after a reboot. The ReplicaSet creates new pods until one is admitted; here that took about
30 s and left 23 failed pods behind (with the own plugin it was usually one). Ollama then ran normally.

Two things I hit on the way that are not caused by the plugin:

- The `pull-model` init container of `ollama-agx.yaml` failed: the Ollama registry now asks for a newer Ollama
  to pull `qwen3.6:35b` (`412 ... requires a newer version of Ollama`). The model was already on the volume, so a
  failed pull is no longer fatal when `ollama show` finds the model.
- vLLM was not tested in this first round: there was no complete model on the AGX. `/var/lib/vllm-agx/hf` has
  93 GB, but these are Xet chunk caches; the snapshot links to the `.safetensors` files point to nothing. vLLM was
  tested later with Qwen4 (next section).

`scripts/check-r39-userspace.sh` (CI) now runs the same init script in a privileged container of the same
image and checks the CSV files, `l4t.csv`, `libcuda` and the closure of the libraries CUDA and NVML load.
On macOS with podman, unpacking `nvidia-l4t-3d-core` into a bind-mounted host folder fails (absolute symlinks,
`Permission denied`); in a folder inside the container it works.

#### Ollama 0.40.21 and Qwen4 (test 2026-12-04)

Same setup, NVIDIA's plugin, AGX Orin 64 GB. `ollama-agx.yaml` moves from Ollama 0.20.5 to 0.40.21. The new
version still picks its JetPack 6 CUDA libraries (`cuda_jetpack6`) and finds the GPU (`compute=8.7
driver=13.2`, 61.1 GiB). Same benchmark as above:

| Model | Ollama 0.20.5 | Ollama 0.40.21 |
|---|---|---|
| qwen3:4b | 37.4 tok/s | 40.0 tok/s |
| qwen3.6:35b | 25.0 tok/s | 55.0 tok/s |
| qwen4:latest | — (needs a newer Ollama) | 32.4 tok/s |

`qwen4:latest` is Qwen4-35B-A3B in Q4_K_M (36 GB download). Despite the name it has 56.4B parameters
(mixture of experts, about 3B active). With the default context of 262144 tokens Ollama reports 22,233 MiB
for it, and it runs 100 % on the GPU. Prompt processing was about 125 tok/s.

#### vLLM with Qwen4 (test 2026-12-04)

Same setup. The Jetson vLLM image of NVIDIA AI IOT (`latest-jetson-orin`, April 2026) is too old for Qwen4, so I
used the upstream image `vllm/vllm-openai:qwen4-arm64-cu132` (2026-12-03, CUDA 13.2.1, built for SBSA). The
official FP8 model is 60 GB and does not fit next to the system in 64 GB, so I took a 4-bit community quant:
`halt95/Qwen4-35B-A3B-W4A16-Merlin` (compressed-tensors, 45 GB on disk), tokenizer from `Qwen/Qwen4-35B-A3B`.
Ollama was scaled to 0 for the test.

```
vllm serve halt95/Qwen4-35B-A3B-W4A16-Merlin --served-model-name=qwen4 --tokenizer=Qwen/Qwen4-35B-A3B
  --trust-remote-code --gpu-memory-utilization=0.70 --max-num-seqs=16 --max-model-len=8192
  --enable-prefix-caching --reasoning-parser=qwen4 --enable-auto-tool-choice --tool-call-parser=qwen4
  '--engram-config={"disk_offload": true}' '--limit-mm-per-prompt={"image":0,"video":0}'
```

- vLLM found the GPU through NVIDIA's plugin: `/etc/nv_tegra_release` is not needed any more, NVML from the
  driver root is enough. No own `LD_LIBRARY_PATH`, no annotation.
- **Memory:** the first start ended with `CUDA out of memory` during the memory profiling (0.5 GiB free). The
  weights took only 20.9 GiB, but vLLM keeps Qwen4's PLE embedding tables in host memory by default
  (`EngramConfig(cpu_offload=True)`). On the Orin host and GPU memory are the same RAM, so this saves nothing.
  `--engram-config={"disk_offload": true}` reads the rows of these tables from the checkpoint files on the NVMe
  instead. With that and `--gpu-memory-utilization=0.70` it started: 22.6 GiB KV cache (404,918 tokens), start
  about 5 minutes (weights 52 s, profiling and warm-up about 4 minutes).
- **Speed** (256 tokens, `temperature` 0, thinking off): 26.6 tok/s for one request (Ollama: 32.4 tok/s),
  time to first token 0.24 s. Four requests at the same time: 80.0 tok/s in total, 20.0 tok/s each.
- Download: the Hugging Face client (`hf`, Xet) stayed at one connection and loaded at about 1.3 MB/s.
  With `HF_HUB_DISABLE_XET=1` it loaded over plain HTTP, between 3 and 76 MB/s.

#### Release `v1.14.7-nvgpu39.2.1-jp7-3` on the AGX Orin and the Orin NX (test 2026-12-05)

The first release with the `glibc` extension and only the r39 line. I upgraded the AGX Orin 64 GB from my test
installer (`jp7-2` plus `glibc`) with `talosctl upgrade --image
ghcr.io/schwankner/custom-installer-jp7:v1.14.7-6.18.65-nvgpu39.2.1-jp7-3`. The manifests stayed as they were.

- The upgrade went through and the node was `Ready` again after a few minutes.
- Extensions: `nvidia-tegra-nvgpu` `39.2.1-jp7-3-6.18.65-talos`, `kernel-modules-clang` `1.3.0`,
  `nvidia-firmware-ext` `r39-v2`, `glibc` `2.44`.
- The three GPU DaemonSets came back by themselves. The node shows `nvidia.com/gpu: 1` (no time-slicing set).
- Ollama 0.40.21: `qwen3:4b` runs 100 % on the GPU (`compute=8.7 driver=13.2`), 40.3 tok/s (before: 40.0).
- As after every reboot, one Ollama pod failed once with `UnexpectedAdmissionError` and the next one started.
  The `jetson-power-mode` pod failed a few times with `services have not yet been read at least once` and then ran.

**Orin NX 16 GB.** The NX still ran the setup from before #99: my own `jetson-device-plugin`, no container
toolkit, Ollama 0.20.5 with the `cdi.k8s.io` annotation. This is the setup of users who come from the
`jp7-2` release, so I switched it the way I describe it for them:

1. `talosctl upgrade` to the `jp7-3` installer. Same extensions as on the AGX, node `Ready` again.
2. `kubectl apply` of `cdi-setup.yaml`, `container-toolkit.yaml` and `device-plugin.yaml`. The plugin DaemonSet has
   the same name as before, so NVIDIA's plugin replaced mine. `cdi-setup` removed the old CDI spec
   `/var/run/cdi/nvidia-jetson.yaml` and the old library directory. Only NVIDIA's spec
   `k8s.device-plugin.nvidia.com-gpu.json` was left. The node showed `nvidia.com/gpu: 0` for a few seconds, then 1.
3. `kubectl apply` of `ollama-cdi.yaml` (without the annotation). The new pod stayed `Pending`
   (`Insufficient nvidia.com/gpu`): the Deployment used the default `RollingUpdate`, and the old pod still held the
   one GPU. After I deleted the old pod, the new one started. `ollama-cdi.yaml` now uses `strategy: Recreate`,
   like `ollama-agx.yaml`. With time-slicing off, every GPU Deployment with one replica needs this. After I applied
   the new manifest, `kubectl rollout restart` worked without help.

Ollama 0.20.5 on the NX, `ollama run --verbose`, three runs each, 100 % on the GPU (`driver=13.2`):
`qwen2.5:0.5b` 65.4–65.8 tok/s, `qwen3:4b` 16.4 tok/s. That matches the table below (66.0 and 16.6).

**Orin Nano Super 8 GB (user report, 2026-12-07).** I do not have this board. A user tested `jp7-3` with NVIDIA's
plugin and 2 replicas on it (issue #95):

- Two llama.cpp pods (embedding and reranking) ran at the same time. A third GPU pod stayed `Pending`.
- 150 requests per service at the same time: embedding 256 ms median, 302 ms p95; reranking 333 ms median,
  503 ms p95.
- Lowest `MemAvailable` 1,247 MiB, no OOM kills, no restarts.
- After a reboot the three GPU DaemonSets and both services came back without help, again with 2 GPU allocations.

The user found one more case. On the **first** rollout the device plugin started before `cdi-setup` had downloaded
the driver root. NVML was not there yet, so the plugin failed its check, and GPU pods failed with
`UnexpectedAdmissionError`. When the download was done, the plugin recovered and registered the GPU. This only
happens when the driver root is new: on the first install and when `cdi-setup.yaml` moves to a new Jetson Linux
release. After a reboot the driver root is already on the disk. I did not add a wait to the plugin DaemonSet,
because it recovers by itself and Deployments replace the failed pods.

#### Making vLLM faster: MTP and a fully quantized model (test 2026-12-06)

Same AGX, same image. The 12-04 comparison was not fair: Ollama 0.40.21 already uses Qwen4's MTP head for
speculative decoding (`adding speculative implementation 'draft-mtp'` in its log), vLLM ran without it. That is
also why Ollama's speed depends on the prompt and vLLM's does not.

Benchmark: OpenAI API, streaming, 256 tokens, `temperature` 0, thinking off. Three prompts (a CPU cache
explanation, a lighthouse story, a bicycle essay), 3 runs each (5 for the last two AutoRound rows), mean of the
decode speed. "4 parallel" is four different requests at the same time, tokens per second in total. Only one
of Ollama and vLLM ran at a time.

| Setup | 1 request | 4 parallel |
|---|---|---|
| Ollama, `qwen4:latest` Q4_K_M, MTP (default), `NUM_PARALLEL=1` | 34.6 tok/s (40.0 / 31.1 / 32.8) | 30.1 tok/s |
| Ollama, same, `NUM_PARALLEL=4`, context 8192 | 34.0 tok/s | 60.4 tok/s |
| vLLM, Merlin W4A16, `disk_offload` (12-04 setup) | 26.7 tok/s | 80.3 tok/s |
| vLLM, Merlin, MTP 1 | 35.3 tok/s | 81.0 tok/s |
| vLLM, Merlin, MTP 2 | 34.7 tok/s | 81.0 tok/s |
| vLLM, Merlin, MTP 3 | 29.6 tok/s | 74.0 tok/s |
| vLLM, Merlin, PLE table in GPU memory | 26.9 tok/s | 82.1 tok/s |
| vLLM, Merlin, PLE table in GPU memory, MTP 1 | 34.9 tok/s | 85.8 tok/s |
| vLLM, LowLatency GPTQ INT4, MTP 1 | 42.3 tok/s (one run at 13, see below) | 97.3 tok/s |
| vLLM, AutoRound W4A16 | 36.9 tok/s | 102.1 tok/s |
| vLLM, AutoRound, MTP 1 | 46.1 tok/s | 118.7 tok/s |
| **vLLM, AutoRound, PLE table in GPU memory, MTP 1** | **47.9 tok/s** | **123.9 tok/s** |

What I found:

- **MTP:** `--speculative-config={"method":"mtp","num_speculative_tokens":1}` uses the MTP weights in the
  checkpoint. About 64 % of the draft tokens are accepted, +32 % for one request. With 2 or 3 draft tokens vLLM
  runs the same MTP layer several times, the acceptance of the second and third token drops to 20–35 % and
  10 %, and it gets slower again. `index_share_for_mtp_iteration`, `VLLM_USE_RUST_FRONTEND=1` and
  `VLLM_SPARSE_INDEXER_MAX_LOGITS_MB=128` (from the AutoRound launch script) changed nothing measurable.
- **The model is the biggest lever.** Merlin only quantizes the routed experts. Its kernel table shows 465
  linear layers in bf16: the Gated DeltaNet projections, attention, shared experts. On the Orin decode is
  limited by memory bandwidth, so every token reads all of these in 16 bit. Ollama's Q4_K_M has them in about
  4 bit. `ultimaterex/Qwen4-35B-A3B-W4A16-AutoRound` (42 GB) quantizes every Linear layer to INT4. Without MTP
  this alone gives 36.9 instead of 26.7 tok/s (+38 %). `Twu31/Qwen4-35B-A3B-INT4-W4A16-LowLatency` (43 GB)
  also quantizes the dense layers and was as fast for one request, but slower with four.
- **PLE table:** `disk_offload` reads each step's rows of the n-gram table from the checkpoint on the NVMe. I
  expected this to be slow, but the rows come from the page cache. `--engram-config={"cpu_offload": false}`
  keeps the table in GPU memory instead (`Qwen4ExpPLEDeviceEmbedding`). It needs 19 GB more memory
  (weights 38.8 instead of 19.7 GiB, `--gpu-memory-utilization=0.85`, 8.5 GiB KV cache left) and is only 1–4 %
  faster. Right after downloading two other models, one request each in the first AutoRound and the LowLatency
  test (both `disk_offload`) dropped to 13 tok/s; probably the rows were not in the page cache any more. A
  second AutoRound run with `disk_offload` (the 46.1 in the table) had no such drop. With the table in GPU
  memory this cannot happen.
- The MoE experts already run on Marlin (`MarlinExperts [w=int4]`); there is nothing to switch there.

Result: vLLM is faster now, also for one request. For one request it is 47.9 against 34.6 tok/s (+38 %), for
four requests at the same time 123.9 against 60.4 tok/s (twice as fast). Time to first token 0.12 s.
`manifests/vllm/vllm-agx.yaml` now has this setup (NodePort 31436). `scripts/deploy-vllm-agx.sh` scales
Ollama to 0 instead of deleting its namespace, because both need most of the 64 GB.

#### Qwen4 on the Orin NX 16 GB (test 2026-12-06)

Qwen4 only exists as the 35B-A3B MoE (plus the FP8 version). The 4-bit builds need 36–42 GB, the NX has
15.4 GB for CPU and GPU together. unsloth's GGUFs (`unsloth/Qwen4-35B-A3B-GGUF`) split every quant into a model
shard and the engram shard (Qwen4's 20B n-gram embedding table, 11.5 GB, IQ4_NL). The engram shard is the same
file in every quant (same sha256), so I downloaded it once and hard-linked it. Model shards: UD-IQ1_S 9.8 GB,
UD-IQ1_M 10.8 GB, UD-IQ2_XXS 11.9 GB, UD-IQ2_XS 13.0 GB, UD-IQ2_M 15.1 GB.

Setup: NX on the r39 image (Talos v1.14.7, `39.2.1-jp7-3`), MAXN (GPU at 918 MHz), NVIDIA's device plugin.
llama.cpp's own image `ghcr.io/ggml-org/llama.cpp:server-cuda13` (arm64, build 13024, commit 2ed8d0971) found
the GPU without changes. Its CUDA archs are 75–121 without 87; the sm_86 code runs on the Orin's sm_87. The
engram stays on the NVMe: `--load-mode mmap --lazy-mode on -ot per_layer_token_embd=CPU` reads its rows on
demand. All 42 layers are on the GPU. Same benchmark as on the AGX, 4 server slots, context 8192.

| Setup | 1 request | 4 parallel | Peak memory |
|---|---|---|---|
| llama.cpp, UD-IQ2_XXS | 13.3 tok/s | 38.3 tok/s | |
| llama.cpp, UD-IQ2_XXS, MTP 1 | 21.0 tok/s | out of memory | 13.7 GB |
| llama.cpp, UD-IQ2_XXS, MTP 1, 2 slots | 21.7 tok/s | 20.0 tok/s | 12.2 GB |
| llama.cpp, UD-IQ1_M | 13.8 tok/s | 40.5 tok/s | |
| **llama.cpp, UD-IQ1_M, MTP 1** | **22.2 tok/s** | **37.7 tok/s** | 11.6 GB |
| llama.cpp, UD-IQ1_M, MTP 2 | 20.8 tok/s | 33.9 tok/s | 11.7 GB |
| llama.cpp, UD-IQ2_XS | does not fit | | |
| Ollama 0.40.21, UD-IQ1_M imported | does not fit | | |

What I found:

- **The NX is compute bound here.** During decoding the GPU load is 98.8 % at 918 MHz. IQ1_M and IQ2_XXS are
  equally fast, so reading the weights is not the limit; the IQ dequantization and the Gated DeltaNet layers
  are. The engram reads from the NVMe do not slow it down either.
- **MTP:** the MTP head is in every unsloth GGUF. `--spec-type draft-mtp --spec-draft-n-max 1` gives +60 % for one
  request; 60–72 % of the draft tokens are accepted. With 2 draft tokens it is slower (acceptance 37–42 %). With
  four requests at once MTP does not help: the GPU is already busy.
- **Memory:** on the Orin the GPU memory (nvmap) counts towards the container's memory cgroup, as kernel memory.
  llama-server's prompt cache in RAM (`--cache-ram`, default 8192 MiB) killed the first four-request run; with
  `--cache-ram 0` it is fine. IQ2_XXS with MTP and four slots still runs the node out of memory (`SystemOOM`,
  it also killed other pods), smaller `-ub` did not help. IQ2_XS does not even load with 13 GB.
- **Ollama 0.40.21** imports the split GGUF (`FROM .../Qwen4-35B-A3B-UD-IQ1_M-*.gguf`), but loads the engram into
  RAM (`load_mode = dio`, `CPU model buffer size = 10986.57 MiB`) and is OOM-killed. `use_mmap` does not change
  that, and Ollama has no option like `--lazy-mode`. Its library only has the 36 GB and larger tags.
- **vLLM** does not fit: even its 4-bit model weights are larger than the NX's memory.
- **Quality:** unsloth's own numbers give UD-IQ2_XXS 93.6 % and UD-IQ1_S 89.6 % of the BF16 accuracy; 1-bit
  quants are worse on long context. A quick check with IQ1_M gave correct answers (17×23=391, Canberra, a
  correct sentence about Talos Linux).

Result: Qwen4 runs on the NX with llama.cpp at 22.2 tok/s for one request and 37.7 tok/s for four, about half of
the AGX. `manifests/llama/llama-nx.yaml` has the IQ1_M + MTP 1 setup (NodePort 31437); `scripts/deploy-llama-nx.sh`
scales the NX's Ollama to 0, because both do not fit at the same time. One pitfall in the manifest: llama-server
turns `_` into `-` in `--flag=value` arguments, so every flag and value is its own list item.

## Flashing the board (JetPack 7 firmware)

The device tree comes from the board's SPI flash, not from the Talos image, so the QSPI firmware has to be
JetPack 7. Both test boards run **Jetson Linux r39.2.2** (UEFI `39.2.2-gcid-48648412`) since 2026-12-01; r39.2.0
was used before. Flash the newest release: older firmware is only worth keeping for backward-compatibility tests.

The flash host needs an x86-64 Ubuntu 22.04/24.04 (it serves NFS to the board over USB), NVIDIA's BSP
(`Jetson_Linux_r39.2.2_aarch64.tbz2`) and the sample rootfs (`Tegra_Linux_Sample-Root-Filesystem_r39.2.2_aarch64.tbz2`,
needed for the initrd even when only the QSPI is written), then `sudo ./apply_binaries.sh`. To write only the QSPI:

```sh
sudo ./tools/kernel_flash/l4t_initrd_flash.sh --qspi-only \
  -p "-c bootloader/generic/cfg/flash_t234_qspi.xml --no-systemimg" \
  --showlogs --network usb0 <config> external
```

Without `--qspi-only` the tool also generates and flashes GPT, ESP and rootfs images for the NVMe. Run it once
with `--no-flash` first (the board must be in recovery mode, the tool reads its board spec), check that
`images/external` is not created, that all partitions in `images/internal/flash.idx` are on `3:0` (QSPI), that
`bootloader/qspi_bootblob_ver.txt` shows the expected release and board ID, and that `tegra234-carveouts.dtbo` is in
the overlay list. Then run the same command with `--flash-only`. The message `ERROR: failed to read rcm_state` in
the dry run is harmless.

- **AGX Orin devkit:** NVIDIA's BSP as it is, config `jetson-agx-orin-devkit`.
- **Seeed reComputer J401 (Orin NX):** Seeed has a `Linux_for_Tegra` branch `r39.2.0` but none for r39.2.2. Its
  `recomputer-orin-j401.conf` is NVIDIA's `jetson-orin-nano-devkit-super` setup with three changes: the HDMI pinmux
  and pad voltage files (`tegra234-mb1-bct-*-p3767-hdmi-a03.dtsi`, both in NVIDIA's BSP), the HDMI DCB overlay
  `tegra234-dcb-p3767-0000-hdmi.dtbo`, and its own DTB `tegra234-j401-p3768-0000+p3767-0000-recomputer.dtb`.
  Compiled, that DTB differs from NVIDIA's `tegra234-p3768-0000+p3767-0000-nv-super.dtb` only by two nodes: a
  micro-USB `connector` under `padctl@3520000/ports/usb2-0` and a `key-suspend` entry in `gpio-keys`. For r39.2.2 I
  copied Seeed's `recomputer-orin-j401.conf` into NVIDIA's r39.2.2 BSP and built the DTB from NVIDIA's r39.2.2
  `nv-super.dtb` plus these two nodes (decompile with `dtc`, add the nodes with the `gpio@2200000` phandle of the new
  DTB, compile again; the result differs from NVIDIA's DTB by the same 14 lines as Seeed's r39.2.0 DTB did). NVIDIA
  changed that DTB in 81 lines between r39.2.0 and r39.2.2, so the old Seeed DTB should not be reused. Seeed's tree
  also replaces five `bpmp_t234-*_prod.bin` blobs, `flash_l4t_t234_nvme.xml` and `l4t_initrd_flash_internal.sh`;
  NVIDIA changed all of them again in r39.2.2, so I kept NVIDIA's versions. The conf also lists the camera overlay
  `tegra234-p3767-camera-p3768-imx219-dual-seeed.dtbo`, which only exists as source; remove it from
  `OVERLAY_DTB_FILE` (it only adds the IMX219 camera nodes).

**Recovery mode.** On the J401, set the jumper on FC_REC and GND (not RST), connect the USB device port to the flash
host and power on; it shows up as `0955:7323 APX`. The AGX devkit can be switched remotely through its debug USB
port (Tegra On-Platform Operator, `0955:7045`) with `tools/board_automation/boardctl -t topo`. After
`talosctl shutdown` the board is off, and `boardctl ... recovery` alone did not reach recovery mode. This order
works: `power_off`, `recovery_down`, `power_on`, then `recovery_up`; the board shows up as `0955:7023 APX`.

**First boot after the flash: use a cold boot on the J401.** With UEFI r39.2.0, the warm reboot that ends
`l4t_initrd_flash.sh` came up without the NVMe: UEFI tried HTTP boot and dropped to the UEFI shell. After a full
power cycle (recovery jumper and USB cable removed, then power off and on) the NVMe booted directly, with no boot
entry set by hand. With r39.2.2 I did the cold boot right away, and the NVMe booted directly. The AGX booted the
NVMe after the warm reboot.

**Check the Talos boot entry after the flash.** The UEFI variables live in the QSPI, so the flash deletes
systemd-boot's `LoaderEntryDefault`. systemd-boot then starts the entry that sorts highest, which can be an older
test image: on both boards it started a left-over `talos-v1.15.0-beta.0.efi` instead of `Talos-v1.14.7~N.efi`.
`talosctl rollback` sets the default to the other entry and reboots; on UEFI 39.2.2 the value persisted. Check
with `talosctl version` and `/sys/firmware/efi/efivars/LoaderEntryDefault-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f`.

## Firmware and image combinations

The QSPI firmware line and the image line do not have to match. On the AGX Orin 64 GB devkit (P3701-0005) all four
combinations below ran on Talos v1.14.7 / kernel 6.18.65 (release `v1.14.7-nvgpu5.13.0-drm-noshim`), with the
`power-mode` DaemonSet active (MAXN, GPU 1300.5 MHz, EMC 3199 MHz). Ollama 0.20.5, 200 tokens, `temperature` 0,
two runs each:

| QSPI firmware | Image | CUDA driver | qwen2.5:0.5b | qwen3:4b | qwen3.6:35b | gemma4:31b |
|---|---|---|---|---|---|---|
| r36.5 (UEFI 36.5.0) | r36 | 12.6 | 145.0–145.2 | 37.6–37.8 | 25.3 | 7.2 |
| r39.2.0 | r36 | 12.6 | 145.2–145.5 | 37.7 | 25.3–25.4 | 7.1–7.2 |
| r36.5 (UEFI 36.5.0) | r39 | 13.2 | 143.8–144.5 | 37.5–37.7 | 25.1–25.2 | 7.1–7.2 |
| r39.2.0 | r39 | 13.2 | see note | | | |
| r39.2.2 (UEFI 39.2.2) | r39 (`39.2.1-jp7-2`) | 13.2 | 144.4–144.6 | 37.6 | 25.6–25.7 | 7.2 |

- In every combination, all modules load, `/dev/dri/renderD128`, `/dev/host1x-fence` and `/dev/nvmap` are
  present, and the node comes back on the GPU after `talosctl reboot`. There were no GPU faults in dmesg.
- The QSPI line makes no measurable difference. The r39 image is within 1 % of the r36 image.
- Note on the last row: r39 on r39 QSPI was measured earlier on v1.14.4 without the `power-mode` DaemonSet
  (qwen2.5:0.5b 108–116, qwen3:4b 27.5, qwen3.6:35b 18, gemma4:31b 6.5 tok/s at 1300.5 MHz). Those numbers are
  lower because EMC and the CPU governor were not set, not because of the firmware.
- `tegra_se` fails to load with `Unknown symbol host1x_*` on both image lines, because the out-of-tree `host1x`
  replaces the in-tree one. It is not needed for the GPU.
- The r36 CDI setup syncs the GPU firmware into `/var/fw-fresh` on every start and points `firmware_class.path`
  there. The r39 setup deletes that copy, so after a switch to r39 the kernel uses the firmware of the image.

Switching lines on a running node (how I moved the test boards between r36 and r39; only the way to r39 is
relevant now): scale GPU workloads to 0, delete the `nvidia-cdi-setup` DaemonSet, stage the
machine config with the other line's module list and installer (`talosctl apply-config --mode=staged -f <full
config>`; JSON 6902 patches are rejected for a multi-document config, and a strategic merge patch would append to
the module list rather than replace it), run `talosctl upgrade --image <other installer>`, then apply the other
line's CDI manifest. Flashing the QSPI does not touch the NVMe, so the installed image keeps booting after it.

**Orin NX 16 GB** (Seeed reComputer J401, P3767-0000), same Talos v1.14.7 release, GPU at 918 MHz from the
`power-mode` DaemonSet, same Ollama settings:

| QSPI firmware | Image | CUDA driver | qwen2.5:0.5b | qwen3:4b |
|---|---|---|---|---|
| r36.5 (UEFI 36.5.0) | r39 | 13.2 | 64.6–65.9 | 16.5–16.6 |
| r39.2.0 | r39 | 13.2 | 65.7–65.8 | not measured |
| r39.2.2 (UEFI 39.2.2) | r39 (`39.2.1-jp7-2`) | 13.2 | 66.0 | 16.6 |

The r39.2.2 rows (both boards, 2026-12-01) were measured with Ollama 0.20.5 after a warm-up request, 200 tokens,
`temperature` 0, seed 42, `num_ctx` 8192 for the two big models. On r39.2.2 the Orin NX has a second DRM device
(`/dev/dri/card0` and `card1`); `renderD128` is unchanged.

The r39 image on r36.5 QSPI loads all 11 modules, survives `talosctl reboot`, and shows no GPU faults in dmesg.
The r36 image on r36 QSPI gives 64.6 and 16.4 tok/s on this board (README), so the speed is the same. Earlier, the
r36 stack (Talos v1.15.0-alpha.2, kernel 7.3) also ran on the r39.2.0 QSPI (qwen2.5:0.5b 66.2 tok/s, qwen3:4b
16.6 tok/s).

Flashing the J401 back to r36.5 (Seeed `Linux_for_Tegra` branch `r36.5.0` on top of NVIDIA's r36.5 BSP, config
`recomputer-orin-j401`, the same `--qspi-only` command as above):
- The branch ships prebuilt DTBs, but `recomputer-orin-j401.conf` also lists the camera overlay
  `tegra234-p3767-camera-p3768-imx219-dual-seeed.dtbo`, which is only in the branch as source. The flash fails
  with `FileNotFoundError` before it writes anything. I removed that overlay from `OVERLAY_DTB_FILE`; it only adds
  the IMX219 camera nodes.
- A `--no-flash` dry run without a board fails with `No Board Spec. and no target connected`. With the board in
  recovery mode, a normal run reads the board spec from it.
- After the flash I did a cold boot (recovery jumper and USB cable removed, power off and on). The board booted
  the NVMe directly.

## Linux 7.3 (Talos 1.15)

The r39 package was built on Linux 7.3.1 (Talos v1.15.0-beta.0) and 7.3.6 (siderolabs/pkgs main, 2026-11-25) and
tested on hardware with 7.3.1. The 7.3 ports and the test setup are on branch `test/pkgs-r39-linux736` (7.3.6) and
`test/pkgs-r39-linux731` (the same code on 7.3.1); `main` still builds for Talos 1.14 / 6.18.

**Kernel fix needed.** Since 8b8ee2e56f95 (Linux 7.2) Orin is reported as pre-silicon and the GPU runs about 7x
slower (`BUGS.md`, Bug 28). `kernel-patches/0001-soc-tegra-fuse-platform-from-hidrev-on-tf-a-socs.patch` fixes it;
siderolabs/pkgs carries it as `kernel/build/patches/0020-soc-tegra-fuse-read-the-platform-from-HIDREV-on-TF-A.patch`.
The bug comes from older board firmware: with r36.5 QSPI firmware the SMCCC SoC revision is `0x401`, with r39.2.2
it is `0x1`, and the platform reads correctly even without the patch. The patch is still needed for boards on
JetPack 6 firmware. NVIDIA confirmed this in the forum (topic 390767, 2026-12-02): in r36.5
`plat_get_soc_revision()` returns `(major << 8) | minor`, on T234 and newer r39 returns only the minor.

**Source ports** (patches against `jetson_39.2.1`). The API changes they follow date from Linux 7.1 and 7.2; the
patches were only built and tested on 7.3:

| Tree | Patch | Why |
|---|---|---|
| nvgpu | `0001-pci-power-gpio-descriptors` | `of_get_named_gpio()` and `<linux/of_gpio.h>` were removed in 7.1 |
| nvgpu | `0002-pmu-trace-prefix-copy` | `strncpy()` was removed in 7.2 |
| nvgpu | `0003-dmabuf-special-vma-zap` | `zap_vma_ptes()` was replaced by `zap_special_vma_range()` in 7.1 |
| nvgpu | `0004-bounded-string-copies` | the other three `strncpy()` calls (nvsched domain, vGPU ECC stats, debugfs PMU trace) |
| nvgpu | `0005-thermal-gpio-descriptor` | `of_get_named_gpio()` was removed in 7.1; `gpio_to_irq()` still exists (`CONFIG_GPIOLIB_LEGACY`), but needs the GPIO number that lookup returned |
| nvidia-oot | `0003-host1x-fence-lock-accessor` | `struct dma_fence` has no `lock` member since 7.1 (1f32f310a13c); use `dma_fence_spinlock()` |
| nvidia-oot | `0004-tegra-drm-atomic-commit` | `struct drm_atomic_state` was renamed to `struct drm_atomic_commit` in 7.2 |
| nvidia-oot | `0005-tegra-drm-drm-timeout-header` | 7.3.6 only: `drm_timeout_abs_to_jiffies()` moved to `drm/drm_timeout.h` (backport of ae72b9c39d28); 7.3.1 does not have the header |

Besides the patches: tegra-drm is built headless, without its display code (now also on 6.18, see above), and
conftest gets `EXTRA_CFLAGS=-fms-anonymous-structs`: since 7.1 Kbuild adds `CONFIG_CC_MS_EXTENSIONS` (with clang
`-fms-anonymous-structs`; 6.19 and 7.0 used `-fms-extensions`) for tagged anonymous structs in the kernel headers,
and conftest does not pick it up.

**Results on 7.3.1** (with the kernel fix, r36.5 QSPI firmware on both boards): `soc0/revision` reads
`Silicon A01`, all 12 modules load, `/dev/dri/renderD128` is present, CUDA 13.2 works. Ollama, the same as on
6.18 and unchanged after a reboot:

| Board | qwen2.5:0.5b | qwen3:4b | qwen3.6:35b | gemma4:31b |
|---|---|---|---|---|
| AGX Orin 64 GB (1300.5 MHz) | 144.5 | 37.7 | 25.2 | 7.2 |
| Orin NX 16 GB (918 MHz) | 66.0 | 16.6 | | |

The only new kernel message is a one-time `workqueue: host1x_cdma is using neither WQ_PERCPU or WQ_UNBOUND`
warning from host1x; it only makes the old default explicit.

**No 7.3.6 image yet.** The Talos imager copies the kernel modules from the directory named after the kernel version
built into Talos (`constants.DefaultKernelVersion`: 7.3.1 in v1.15.0-beta.0, 7.3.5 on Talos main in late November
2026). A kernel of another version builds, but the UKI step fails with
`copying kernel modules from .../usr/lib/modules failed: stat .../7.3.1-talos: no such file or directory`. Talos does
not publish imager or installer-base images for main, so a hardware test needs a Talos release whose kernel version
matches the one in pkgs.

## Upgrade pitfalls seen on a Jetson with these images

- **Stale boot entry** (see `BUGS.md`, Bug 25): on an upgrade from Talos v1.14.4 or older, a failed kexec makes
  Talos revert to the old UKI; disable kexec first (`kernel.kexec_load_disabled: "1"`). Fixed from v1.14.5 on.
  After an install, check what runs (`talosctl get extensions`); the version tag alone can be identical.
- **ESP space:** each UKI is about 575 MB (the initramfs carries the kernel modules). A 2 GB ESP holds three at
  most; the installer fails with `no space left on device` when it is full.
- **Same tag, new image:** `talosctl upgrade --image <tag>` reuses an image the node already pulled under that
  tag. Use a new tag or `--image repo@sha256:<digest>`.
- **Moving a node from r36 to r39: take the r36 CDI setup away first.** Before the node boots the r39 driver for the
  first time, delete the r36 `nvidia-cdi-setup` DaemonSet and scale the GPU workloads to 0. Otherwise the r36
  DaemonSet points `firmware_class.path` at the r36 GA10B firmware in `/var/fw-fresh`, which is the hard-reset
  case described under "Userspace and firmware". After the upgrade apply `manifests/gpu/cdi-setup.yaml`: it
  deletes `/var/fw-fresh` and installs the r39 userspace libraries, then start the workloads again.

## CI

| Workflow | What |
|---|---|
| `validate-r39-build.yaml` | package build against the Talos kernel: fast compile check, then the full BuildKit job; checks the `.ko` files, signatures, vermagic and paths. About 85 min, needs the signing key secrets |
| `check-r39-userspace.yaml` | library download and closure check, firmware assembly (about 2 min, weekly) |
| `build-extensions.yaml` / `release.yaml` | kernel, `kernel-modules-clang`, base installer, nvgpu and firmware extensions, UKI, USB image and installer |

## Not covered

- CUDA 13 container images (the driver libraries are CUDA 13.2; a CUDA 12.6 image ran fine on top).
- MAXN Super (needs a carrier board with the cooling for it).
- NvSciIpc (`nvsciipc.ko`) is not built; `libnvsciipc.so` works without `/dev/nvsciipc` for compute.
- Licensing: the packages are NVIDIA's (NVIDIA Driver License Agreement). The libraries are downloaded by the
  node; the firmware extension and the installer image contain NVIDIA's firmware, as the r36 firmware extension
  already does.
