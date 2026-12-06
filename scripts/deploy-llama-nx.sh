#!/usr/bin/env bash
# deploy-llama-nx.sh — Deploy Qwen4 with llama.cpp on the Orin NX (NodePort 31437).
#
# The model needs about 11.6 GB of the NX's 15.4 GB, so this scales the NX's
# Ollama deployment to 0 (its models stay on disk). The API is OpenAI-compatible at /v1.
set -euo pipefail
source "$(dirname "$0")/common.sh"

KUBECONFIG_PATH="${KUBECONFIG_PATH:-${REPO_ROOT}/kubeconfig}"
MANIFEST="${MANIFEST:-${REPO_ROOT}/manifests/llama/llama-nx.yaml}"

check_kubectl
[[ -f "${MANIFEST}" ]] || error "Manifest not found: ${MANIFEST}"
[[ -f "${KUBECONFIG_PATH}" ]] || error "kubeconfig not found: ${KUBECONFIG_PATH}. Run talosctl kubeconfig first."

export KUBECONFIG="${KUBECONFIG_PATH}"

info "Scaling ollama to 0 (if present)..."
kubectl -n ollama scale deployment/ollama --replicas=0 2>/dev/null || true

info "Applying the llama.cpp NX manifest..."
kubectl apply -f "${MANIFEST}"

info "Waiting for rollout (the first start downloads 22.3 GB)..."
kubectl rollout status deployment/llama-nx -n llama-nx --timeout=7200s

info "llama.cpp NX is ready at: http://10.0.10.38:31437/v1"
info "Models API:              http://10.0.10.38:31437/v1/models"
info "Chat API:                http://10.0.10.38:31437/v1/chat/completions"
