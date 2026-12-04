#!/usr/bin/env bash
# check-r39-userspace.sh — run the restore-libs.sh of manifests/gpu/cdi-setup.yaml (the very
# script the node's init container runs, in the same image) against NVIDIA's apt repository and
# verify the driver root it builds for NVIDIA's device plugin:
#   - NVIDIA's CSV files devices.csv, drivers.csv and l4t.csv (written by NVIDIA's nv-load-gpu-libs.sh)
#     are there, and l4t.csv lists libcuda;
#   - libcuda.so.1.1 is an AArch64 ELF and large, /etc/nv_tegra_release exists;
#   - the libraries the device plugin (NVML) and CUDA need are there;
#   - the DT_NEEDED closure of the NVIDIA libraries is complete inside the root (system libraries
#     excepted);
#   - a second run skips.
# The script needs root and bind mounts, so it runs in a privileged container.
#
# Usage: scripts/check-r39-userspace.sh [workdir]     (needs python3 with PyYAML, and docker or podman)
# Env:   CONTAINER_RUNTIME (default: docker, or podman if docker is missing)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST="${ROOT}/manifests/gpu/cdi-setup.yaml"
WORK="${1:-$(mktemp -d)}"
mkdir -p "${WORK}"
RT="${CONTAINER_RUNTIME:-$(command -v docker >/dev/null 2>&1 && echo docker || echo podman)}"

# The script and the image of the restore-libs init container, taken from the manifest.
python3 - "${MANIFEST}" "${WORK}" <<'EOF'
import sys, yaml
manifest, work = sys.argv[1], sys.argv[2]
docs = [d for d in yaml.safe_load_all(open(manifest)) if d]
cm = next(d for d in docs if d["kind"] == "ConfigMap")
ds = next(d for d in docs if d["kind"] == "DaemonSet")
init = next(c for c in ds["spec"]["template"]["spec"]["initContainers"] if c["name"] == "restore-libs")
open(f"{work}/restore-libs.sh", "w").write(cm["data"]["restore-libs.sh"])
open(f"{work}/image", "w").write(init["image"])
EOF
[[ -s "${WORK}/restore-libs.sh" ]] || { echo "[ERROR] restore-libs.sh not found in ${MANIFEST}" >&2; exit 1; }
sh -n "${WORK}/restore-libs.sh"

cat > "${WORK}/verify.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
R=/work/csvroot
C="${R}/etc/nvidia-container-runtime/host-files-for-container.d"

DEST="${R}" sh /check/restore-libs.sh
echo "--- second run must skip"
DEST="${R}" sh /check/restore-libs.sh | grep -q "already present" \
  || { echo "[ERROR] second run did not skip" >&2; exit 1; }

apt-get install -y -qq binutils >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq binutils >/dev/null; }

fail=0
for f in devices.csv drivers.csv l4t.csv; do
  [[ -s "${C}/${f}" ]] || { echo "[ERROR] ${f} missing" >&2; fail=1; }
done
grep -q '^lib, */opt/nvidia/l4t-gpu-libs/nvgpu/libcuda.so.1.1$' "${C}/l4t.csv" \
  || { echo "[ERROR] l4t.csv does not list libcuda.so.1.1" >&2; fail=1; }
[[ -s "${R}/etc/nv_tegra_release" ]] || { echo "[ERROR] etc/nv_tegra_release missing" >&2; fail=1; }

CUDA="${R}/opt/nvidia/l4t-gpu-libs/nvgpu/libcuda.so.1.1"
size=$(stat -c %s "${CUDA}" 2>/dev/null || echo 0)
(( size > 50000000 )) || { echo "[ERROR] libcuda.so.1.1 is only ${size} bytes" >&2; fail=1; }
readelf -h "${CUDA}" | grep -q AArch64 || { echo "[ERROR] libcuda.so.1.1 is not an AArch64 ELF" >&2; fail=1; }

N="${R}/usr/lib/aarch64-linux-gnu/nvidia"
for l in libnvidia-ml.so.1 libnvidia-rmapi-tegra.so.595.78 libnvidia-ptxjitcompiler.so.1 \
         libnvcucompat.so libnvrm_gpu.so libnvrm_mem.so libnvsciipc.so; do
  [[ -e "${N}/${l}" ]] || { echo "[ERROR] usr/lib/aarch64-linux-gnu/nvidia/${l} missing" >&2; fail=1; }
done

# DT_NEEDED closure, starting from the libraries CUDA and NVML load (libcuda dlopen()s the PTX JIT
# compiler, libnvcucompat and libnvidia-rmapi-tegra), inside the library directories of the root.
DIRS=("${N}" "${R}/usr/lib/aarch64-linux-gnu" "${R}/opt/nvidia/l4t-gpu-libs/nvgpu")
is_system_lib() {
  case "$1" in
    libc.so*|libm.so*|libdl.so*|librt.so*|libpthread.so*|libgcc_s.so*|libstdc++.so*|libutil.so*|libresolv.so*|ld-linux-aarch64.so*) return 0 ;;
  esac
  return 1
}
path_of() { for d in "${DIRS[@]}"; do [[ -e "${d}/$1" ]] && { echo "${d}/$1"; return 0; }; done; return 1; }
queue=(libcuda.so.1 libnvidia-ml.so.1 libnvidia-ptxjitcompiler.so.1 libnvcucompat.so libnvidia-rmapi-tegra.so.595.78)
declare -A seen=()
while (( ${#queue[@]} )); do
  n="${queue[0]}"; queue=("${queue[@]:1}")
  [[ -n "${seen[${n}]:-}" ]] && continue
  seen["${n}"]=1
  f="$(path_of "${n}")" || { echo "[ERROR] ${n} is needed but not in the driver root" >&2; fail=1; continue; }
  while IFS= read -r d; do
    is_system_lib "${d}" || queue+=("${d}")
  done < <(readelf -d "${f}" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
done
checked=${#seen[@]}

(( fail == 0 )) || exit 1
echo "[OK] r39 driver root: $(du -sh "${R}" | cut -f1), libcuda.so.1.1 ${size} bytes," \
     "$(grep -c '^lib' "${C}/drivers.csv") lib rows in drivers.csv, closure of ${checked} libraries complete"
EOF

"${RT}" run --rm --privileged --platform linux/arm64 \
  -v "${WORK}/restore-libs.sh:/check/restore-libs.sh:ro" \
  -v "${WORK}/verify.sh:/check/verify.sh:ro" \
  "$(cat "${WORK}/image")" bash /check/verify.sh
