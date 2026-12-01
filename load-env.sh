# shellcheck shell=bash
# ---------------------------------------------------------------------------
# load-env.sh — Settings loader shared by setup.sh and smoke-test.sh.
#
# Precedence: variable set in the environment > env file > in-script default.
# The env file is ${ENV_FILE} when it is set, otherwise .env next to the scripts,
# so one checkout can drive several clusters, each from its own env file:
#
#   ENV_FILE=~/clusters/other.env ./setup.sh
#
# A script uses it in this order:
#   source "${SCRIPT_DIR}/load-env.sh"
#   remember_caller_settings   # before the script assigns its defaults
#   ...defaults...
#   load_env_file              # reads the env file, then restores the caller's values
#
# MIRRORS is an array and cannot come from the environment; set it in the env file.
# ---------------------------------------------------------------------------

KIND_MAC_SETTINGS=(
  CLUSTER_NAME K8S_VERSION SINGLE_NODE ENABLE_INGRESS ENABLE_REGISTRY
  LOCAL_REGISTRY_NAME LOCAL_REGISTRY_PORT STORAGE_ROOT
  ISTIO_VERSION GATEWAY_API_VERSION CERT_MANAGER_VERSION MONITORING_CRDS_VERSION
  ISTIO_LISTEN_ADDRESS ISTIO_HTTP_PORT ISTIO_HTTPS_PORT ISTIO_NODEPORT_HTTP ISTIO_NODEPORT_HTTPS
)

# Records the settings the caller set to a non-empty value, as shell assignments.
# An empty value (ENABLE_INGRESS= ./setup.sh) leaves the env file or the default in force.
remember_caller_settings() {
  KIND_MAC_CALLER_SETTINGS=""
  local name
  for name in "${KIND_MAC_SETTINGS[@]}"; do
    if [[ -n "${!name:-}" ]]; then
      KIND_MAC_CALLER_SETTINGS+="$(printf '%s=%q' "${name}" "${!name}")"$'\n'
    fi
  done
}

# Sources the env file over the defaults, then puts back what the caller set.
load_env_file() {
  if [[ -n "${ENV_FILE:-}" && ! -f "${ENV_FILE}" ]]; then
    echo "ENV_FILE=${ENV_FILE} does not exist. Point ENV_FILE at an existing file, such as a copy of" \
         ".env.example, or unset ENV_FILE to read .env next to the scripts." >&2
    exit 1
  fi
  local file="${ENV_FILE:-${SCRIPT_DIR}/.env}"
  # A relative path is taken from the current directory; without this, `source`
  # would search PATH first for a name with no slash.
  [[ "${file}" == /* ]] || file="${PWD}/${file}"
  if [[ -f "${file}" ]]; then
    # shellcheck source=/dev/null
    source "${file}"
  fi
  eval "${KIND_MAC_CALLER_SETTINGS}"
}
