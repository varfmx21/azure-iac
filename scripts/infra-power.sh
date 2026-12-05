#!/usr/bin/env bash
# ForgeTask: non-destructive power management. Never deletes resources or logs.
# Run from a trusted shell after Azure login; GitHub uses the infrastructure UAMI.
set -Eeuo pipefail

RG="${RG:-rg-forgetask-baseline}"
AKS="${AKS:-aks-forgetask-baseline}"
AGW="${AGW:-agw-forgetask-waf}"
DB="${DB:-psql-forgetask-w9lsxv}"
ACTION="${1:-status}"

case "$ACTION" in start|stop|status) ;; *) echo 'Usage: infra-power.sh {start|stop|status}' >&2; exit 2 ;; esac
command -v az >/dev/null
command -v jq >/dev/null
SUB_ID=$(az account show --query id -o tsv)
if [[ -n "${EXPECTED_SUBSCRIPTION_ID:-}" && "$SUB_ID" != "$EXPECTED_SUBSCRIPTION_ID" ]]; then
  echo 'ERROR: Unexpected active Azure subscription.' >&2
  exit 1
fi
# Do not operate against a subscription chosen implicitly for a write operation.
if [[ "$ACTION" != status && -z "${EXPECTED_SUBSCRIPTION_ID:-}" ]]; then
  echo 'Set EXPECTED_SUBSCRIPTION_ID to your authorized subscription ID before start/stop.' >&2
  exit 2
fi
trap 'rc=$?; echo "ERROR: Operation failed (exit $rc). Run status before retrying; completed steps are not rolled back." >&2; exit "$rc"' ERR

db_state() { az postgres flexible-server show -g "$RG" -n "$DB" --query state -o tsv; }
gw_state() { az network application-gateway show -g "$RG" -n "$AGW" --query operationalState -o tsv; }
gw_provisioning() { az network application-gateway show -g "$RG" -n "$AGW" --query provisioningState -o tsv; }
aks_state() { az aks show -g "$RG" -n "$AKS" --query powerState.code -o tsv; }
aks_provisioning() { az aks show -g "$RG" -n "$AKS" --query provisioningState -o tsv; }

wait_state() {
  local expected="$1" current attempt
  shift
  for ((attempt=1; attempt<=80; attempt++)); do
    if current=$("$@"); then
      printf '%s: %s (expected %s)\n' "$1" "$current" "$expected"
      if [[ "$current" == "$expected" ]]; then return 0; fi
      if [[ "$current" == Failed || "$current" == Canceled ]]; then return 1; fi
    else
      echo "State query failed; retrying ($attempt/80)." >&2
    fi
    sleep 15
  done
  echo "ERROR: $1 did not reach $expected" >&2
  return 1
}

show_status() {
  local db gw gp aks ap
  db=$(db_state); gw=$(gw_state); gp=$(gw_provisioning)
  aks=$(aks_state); ap=$(aks_provisioning)
  echo '=== ForgeTask power status ==='
  printf 'PostgreSQL:          %s\n' "$db"
  printf 'Application Gateway: %s / %s\n' "$gw" "$gp"
  printf 'AKS:                 %s / %s\n' "$aks" "$ap"
}

# On unexpected/transitional states, refuse the write. Inspect status and retry
# when the existing operation finishes. Azure CLI start/stop commands wait by default.
ensure_power() {
  local label="$1" target="$2" from="$3" state_fn="$4" current
  shift 4
  current=$("$state_fn")
  case "$current" in
    "$target") echo "$label already $target; skipping operation." ;;
    "$from") "$@" ;;
    *) echo "ERROR: $label is $current; inspect status before retrying." >&2; return 1 ;;
  esac
  wait_state "$target" "$state_fn"
}

validate_gateway() {
  local health attempt
  for ((attempt=1; attempt<=60; attempt++)); do
    if health=$(az network application-gateway show-backend-health -g "$RG" -n "$AGW" -o json); then
      if jq -e '
        [ .backendAddressPools[]?.backendHttpSettingsCollection[]?
          | select(any(.servers[]?; .health == "Healthy"))
          | .backendHttpSettings.id ] as $healthy
        | ($healthy | any(contains("forgetask-service-8080")))
          and ($healthy | any(contains("forgetask-frontend-service-3000")))
      ' >/dev/null <<< "$health"; then
        echo 'Both ForgeTask backend services have a healthy target.'
        return 0
      fi
    fi
    echo "Waiting for AGIC and backend probes ($attempt/60)."
    sleep 15
  done
  echo 'ERROR: Backend health not confirmed. Resources are left running for diagnosis.' >&2
  return 1
}

case "$ACTION" in
  start)
    echo '1/4 PostgreSQL'
    ensure_power PostgreSQL Ready Stopped db_state az postgres flexible-server start -g "$RG" -n "$DB"
    echo '2/4 Application Gateway (before AKS/AGIC)'
    ensure_power ApplicationGateway Running Stopped gw_state az network application-gateway start -g "$RG" -n "$AGW"
    wait_state Succeeded gw_provisioning
    echo '3/4 AKS'
    ensure_power AKS Running Stopped aks_state az aks start -g "$RG" -n "$AKS"
    wait_state Succeeded aks_provisioning
    echo '4/4 Backend readiness'
    validate_gateway
    show_status
    echo 'SUCCESS: Azure resources and both backends ready. Verify HTTPS/login and log ingestion separately.'
    ;;
  stop)
    echo '1/3 AKS and AGIC (before stopping gateway)'
    ensure_power AKS Stopped Running aks_state az aks stop -g "$RG" -n "$AKS"
    wait_state Succeeded aks_provisioning
    echo '2/3 Application Gateway'
    ensure_power ApplicationGateway Stopped Running gw_state az network application-gateway stop -g "$RG" -n "$AGW"
    echo '3/3 PostgreSQL'
    ensure_power PostgreSQL Stopped Ready db_state az postgres flexible-server stop -g "$RG" -n "$DB"
    show_status
    echo 'SUCCESS: Compute stopped. IPs, private endpoints, storage, logs and other persistent resources are retained.'
    ;;
  status)
    show_status
    ;;
esac
