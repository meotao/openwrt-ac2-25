#!/usr/bin/env bash
# [INPUT]: 依赖 scripts/versions.env、已拉取的 openwrt-common 目录与环境变量 BEECONMINI_{LOCAL_DIR,DEPLOY_KEY,REPO_TOKEN} / OPENSURGE_{LOCAL_DIR,DEPLOY_KEY,REPO_TOKEN}；参数为 <openwrt_dir> [common_dir]
# [OUTPUT]: 拉取独立仓 AC2 硬件管理三件套，并委托 openwrt-common 集成修补后的 MaoFan（启用 --enable-ac2-rtlgsw）与 OpenSurge 至 <openwrt_dir>/package
# [POS]: scripts/ 的薄封装包集成编排器，在 feeds update 之前执行
# [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/versions.env
source "${SCRIPT_DIR}/versions.env"
# shellcheck source=scripts/common-lib.sh
source "${SCRIPT_DIR}/common-lib.sh"

OPENWRT_DIR="$(cd "${1:?Usage: integrate-packages.sh <openwrt_dir> [common_dir]}" && pwd)"
if [ -n "${2:-}" ]; then
  COMMON_DIR="$(cd "${2}" && pwd)"
else
  COMMON_DIR="$(resolve_common_dir "${REPO_ROOT}")"
fi

test -x "${COMMON_DIR}/scripts/integrate-common-packages.sh" || {
  echo "ERROR: 缺少 ${COMMON_DIR}/scripts/integrate-common-packages.sh，请先执行 scripts/fetch-common.sh" >&2
  exit 1
}

TMP_WORK="$(mktemp -d)"
trap 'rm -rf "${TMP_WORK}"' EXIT

clone_ref() {
  local repo_url="$1"
  local ref="$2"
  local dest="$3"
  shift 3
  mkdir -p "${dest}"
  git -C "${dest}" init --quiet
  git -C "${dest}" "$@" fetch --quiet --depth=1 "${repo_url}" "${ref}"
  git -C "${dest}" checkout --quiet --detach FETCH_HEAD
}

echo "=== 1. 整合 AC2 硬件管理三件套 (${BEECONMINI_PKGS_REF}) ==="
BEECONMINI_STAGE="${TMP_WORK}/beeconmini-ac2-packages"
if [ -n "${BEECONMINI_LOCAL_DIR:-}" ]; then
  if [ ! -f "${BEECONMINI_LOCAL_DIR}/luci-app-beeconmini-ac2/Makefile" ]; then
    echo "ERROR: BEECONMINI_LOCAL_DIR 无效: ${BEECONMINI_LOCAL_DIR}" >&2
    exit 1
  fi
  cp -a "${BEECONMINI_LOCAL_DIR}" "${BEECONMINI_STAGE}"
  echo ">>> 使用本地 BeeconMini 设备包源码目录: ${BEECONMINI_LOCAL_DIR}"
elif [ -n "${BEECONMINI_DEPLOY_KEY:-}" ]; then
  BM_KEY_FILE="${TMP_WORK}/beeconmini_deploy_key"
  BM_KNOWN_HOSTS="${TMP_WORK}/bm_known_hosts"
  printf '%s\n' "${BEECONMINI_DEPLOY_KEY}" > "${BM_KEY_FILE}"
  chmod 0600 "${BM_KEY_FILE}"
  BM_SSH_URL="git@github.com:${BEECONMINI_PKGS_REPO#https://github.com/}.git"
  echo ">>> 使用单仓只读 Deploy Key 拉取 ${BM_SSH_URL} (${BEECONMINI_PKGS_REF})"
  GIT_SSH_COMMAND="ssh -i ${BM_KEY_FILE} -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=${BM_KNOWN_HOSTS}" \
    clone_ref "${BM_SSH_URL}" "${BEECONMINI_PKGS_REF}" "${BEECONMINI_STAGE}"
else
  BM_GIT_AUTH_ARGS=()
  if [ -n "${BEECONMINI_REPO_TOKEN:-}" ]; then
    BM_AUTH_B64="$(printf 'x-access-token:%s' "${BEECONMINI_REPO_TOKEN}" | base64 | tr -d '\n')"
    BM_GIT_AUTH_ARGS=(-c "http.https://github.com/.extraheader=AUTHORIZATION: basic ${BM_AUTH_B64}")
  fi
  if ! clone_ref "${BEECONMINI_PKGS_REPO}.git" "${BEECONMINI_PKGS_REF}" "${BEECONMINI_STAGE}" ${BM_GIT_AUTH_ARGS[@]+"${BM_GIT_AUTH_ARGS[@]}"}; then
    echo "ERROR: 拉取 ${BEECONMINI_PKGS_REPO} (${BEECONMINI_PKGS_REF}) 失败。请配置 BEECONMINI_DEPLOY_KEY / BEECONMINI_REPO_TOKEN 或设置 BEECONMINI_LOCAL_DIR。" >&2
    exit 1
  fi
fi

if [ -x "${BEECONMINI_STAGE}/scripts/verify-repo.sh" ]; then
  bash "${BEECONMINI_STAGE}/scripts/verify-repo.sh"
fi

TARGET_DIR="${OPENWRT_DIR}/package/beeconmini"
rm -rf "${TARGET_DIR}"
mkdir -p "${TARGET_DIR}"

for pkg in kmod-bm-gsw beeconmini-hw-daemons luci-app-beeconmini-ac2; do
  src="${BEECONMINI_STAGE}/${pkg}"
  if [ ! -f "${src}/Makefile" ]; then
    echo "ERROR: 缺少预期包目录: ${src}" >&2
    exit 1
  fi
  cp -a "${src}" "${TARGET_DIR}/${pkg}"
done
echo "✓ AC2 硬件管理三件套已就位 (kmod-bm-gsw / beeconmini-hw-daemons / luci-app-beeconmini-ac2)"

echo "=== 2. 委托 openwrt-common 整合 MaoFan（含 AC2 9 口补丁）与 OpenSurge ==="
bash "${COMMON_DIR}/scripts/integrate-common-packages.sh" "${OPENWRT_DIR}" --enable-ac2-rtlgsw
