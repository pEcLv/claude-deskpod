#!/usr/bin/env bash
# DeskPod hostrun: delegate heavy builds/transcodes/CLI tasks back to the host via SSH.
set -euo pipefail

CONF_FILE="${HOME}/.deskpod/hostrun.conf"

usage() {
  cat <<'EOF'
Usage: hostrun [options] [--] <command...>

Run a command on the host machine over the optional DeskPod SSH bridge.
When executed inside a mapped directory (/workspace/code, /workspace/Desktop,
/workspace/Downloads, /skills), the working directory is automatically
translated to the corresponding path on the host.

Options:
  --test              Verify connectivity, SSH auth, and detect host OS
  --status            Show current hostrun configuration and directory mappings
  --shell             Open an interactive SSH shell on the host
  --host-cwd <dir>    Explicit working directory on the host
  -h, --help          Show this help
EOF
}

if [ $# -eq 0 ]; then
  usage
  exit 1
fi

if [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
  usage
  exit 0
fi

if [ ! -r "${CONF_FILE}" ]; then
  echo "hostrun is not configured yet." >&2
  echo "Run: deskpod-hostrun-setup" >&2
  exit 1
fi

# shellcheck source=/dev/null
source "${CONF_FILE}"

SSH_OPTS=(
  -F "${HOME}/.ssh/config"
  -p "${HOSTRUN_PORT:-22}"
  -i "${HOSTRUN_KEY:-${HOME}/.ssh/deskpod_hostrun}"
  -o IdentitiesOnly=yes
  -o StrictHostKeyChecking=accept-new
  -o ConnectTimeout=5
)

detect_host_os() {
  if [ "${HOSTRUN_HOST_OS:-auto}" != "auto" ]; then
    printf '%s' "${HOSTRUN_HOST_OS}"
    return
  fi
  local probe
  probe="$(ssh "${SSH_OPTS[@]}" -o BatchMode=yes "${HOSTRUN_USER}@${HOSTRUN_HOST}" 'uname -s 2>/dev/null || echo WINDOWS' 2>/dev/null || true)"
  case "${probe}" in
    Darwin*|Linux*|FreeBSD*)
      printf 'posix'
      ;;
    *)
      printf 'windows'
      ;;
  esac
}

translate_cwd() {
  local cwd="$1"
  local host_os="$2"
  local pairs=(
    "/workspace/code|${MAP_CODE:-}"
    "/workspace/Desktop|${MAP_DESKTOP:-}"
    "/workspace/Downloads|${MAP_DOWNLOADS:-}"
    "/skills|${MAP_SKILLS:-}"
  )

  local pair prefix target rel translated
  for pair in "${pairs[@]}"; do
    prefix="${pair%%|*}"
    target="${pair#*|}"
    [ -z "${target}" ] && continue
    if [ "${cwd}" = "${prefix}" ] || [[ "${cwd}" == "${prefix}/"* ]]; then
      rel="${cwd#${prefix}}"
      if [ "${host_os}" = "windows" ]; then
        rel="${rel//\//\\}"
        target="${target%\\}"
        translated="${target}${rel}"
      else
        target="${target%/}"
        translated="${target}${rel}"
      fi
      printf '%s' "${translated}"
      return 0
    fi
  done
  return 1
}

if [ "$1" = "--status" ]; then
  echo "DeskPod hostrun status:"
  echo "  Target:        ${HOSTRUN_USER}@${HOSTRUN_HOST}:${HOSTRUN_PORT}"
  echo "  Host OS:       ${HOSTRUN_HOST_OS}"
  echo "  Key:           ${HOSTRUN_KEY}"
  echo "  Mappings:"
  echo "    /workspace/code      -> ${MAP_CODE:-(not mapped)}"
  echo "    /workspace/Desktop   -> ${MAP_DESKTOP:-(not mapped)}"
  echo "    /workspace/Downloads -> ${MAP_DOWNLOADS:-(not mapped)}"
  echo "    /skills              -> ${MAP_SKILLS:-(not mapped)}"
  exit 0
fi

if [ "$1" = "--test" ]; then
  echo "Testing hostrun bridge to ${HOSTRUN_USER}@${HOSTRUN_HOST}:${HOSTRUN_PORT}..."
  if ! nc -z -w 3 "${HOSTRUN_HOST}" "${HOSTRUN_PORT}" 2>/dev/null; then
    echo "FAIL: Cannot reach ${HOSTRUN_HOST}:${HOSTRUN_PORT}." >&2
    echo "      Make sure hostrun is enabled on the host (windows\\hostrun-setup.bat or bin/deskpod hostrun-enable)" >&2
    echo "      and the host OpenSSH server is running." >&2
    exit 1
  fi
  detected="$(detect_host_os)"
  if [ "${HOSTRUN_HOST_OS:-auto}" = "auto" ]; then
    sed -i "s/^HOSTRUN_HOST_OS=.*/HOSTRUN_HOST_OS=\"${detected}\"/" "${CONF_FILE}" 2>/dev/null || true
  fi
  if [ "${detected}" = "windows" ]; then
    info="$(ssh "${SSH_OPTS[@]}" -o BatchMode=yes "${HOSTRUN_USER}@${HOSTRUN_HOST}" 'hostname' 2>&1)"
  else
    info="$(ssh "${SSH_OPTS[@]}" -o BatchMode=yes "${HOSTRUN_USER}@${HOSTRUN_HOST}" 'uname -srm && hostname' 2>&1)"
  fi
  echo "OK: Connected to host (os=${detected}):"
  printf '  %s\n' "${info}"
  exit 0
fi

HOST_CWD=""
INTERACTIVE_SHELL=false

while [ $# -gt 0 ]; do
  case "$1" in
    --shell)
      INTERACTIVE_SHELL=true
      shift
      break
      ;;
    --host-cwd)
      HOST_CWD="${2:-}"
      shift 2
      ;;
    --)
      shift
      break
      ;;
    *)
      break
      ;;
  esac
done

HOST_OS="$(detect_host_os)"
if [ -z "${HOST_CWD}" ]; then
  HOST_CWD="$(translate_cwd "${PWD}" "${HOST_OS}" || true)"
fi

if [ "${INTERACTIVE_SHELL}" = "true" ]; then
  exec ssh -t "${SSH_OPTS[@]}" "${HOSTRUN_USER}@${HOSTRUN_HOST}"
fi

if [ $# -eq 0 ]; then
  echo "Error: missing command to run on host." >&2
  usage
  exit 1
fi

# Build safely quoted command string
CMD_STR=""
for arg in "$@"; do
  if [ -n "${CMD_STR}" ]; then
    CMD_STR="${CMD_STR} "
  fi
  CMD_STR="${CMD_STR}$(printf '%q' "${arg}")"
done

TTY_FLAG=""
if [ -t 0 ] && [ -t 1 ]; then
  TTY_FLAG="-t"
fi

if [ "${HOST_OS}" = "windows" ]; then
  # On Windows OpenSSH (default cmd.exe or PowerShell), pass raw command cleanly
  RAW_CMD="$*"
  if [ -n "${HOST_CWD}" ]; then
    REMOTE_CMD="cd /d \"${HOST_CWD}\" && ${RAW_CMD}"
  else
    REMOTE_CMD="${RAW_CMD}"
  fi
  # shellcheck disable=SC2086
  exec ssh ${TTY_FLAG} "${SSH_OPTS[@]}" -o BatchMode=yes "${HOSTRUN_USER}@${HOSTRUN_HOST}" "${REMOTE_CMD}"
else
  if [ -n "${HOST_CWD}" ]; then
    REMOTE_CMD="cd $(printf '%q' "${HOST_CWD}") && ${CMD_STR}"
  else
    REMOTE_CMD="${CMD_STR}"
  fi
  # shellcheck disable=SC2086
  exec ssh ${TTY_FLAG} "${SSH_OPTS[@]}" -o BatchMode=yes "${HOSTRUN_USER}@${HOSTRUN_HOST}" "${REMOTE_CMD}"
fi
