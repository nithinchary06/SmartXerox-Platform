#!/usr/bin/env bash
set -euo pipefail
mkdir -p services
clone_service() {
  local name="$1"
  local repo="https://github.com/nithinchary06/${name}.git"
  local dir="services/${name}"
  if [[ ! -d "${dir}/.git" ]]; then
    git clone --depth 1 "${repo}" "${dir}"
  else
    echo "Already cloned: ${dir}"
  fi
}
clone_service SmartXerox-Shop-Service
clone_service SmartXerox-Document-Service
clone_service SmartXerox-Pricing-Service
clone_service SmartXerox-Order-Service
clone_service SmartXerox-Payment-Service
clone_service SmartXerox-Printer-Service
clone_service SmartXerox-Print-Queue-Service
printf '\nAll service source repositories are ready under services/.\n'
