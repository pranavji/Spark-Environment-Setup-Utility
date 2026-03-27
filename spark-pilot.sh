#!/bin/bash
# =============================================================
# spark-pilot.sh
# Entry point for the Spark Environment Setup Utility.
#
# Usage:
#   bash spark-pilot.sh -u | --update-versions
#   bash spark-pilot.sh -t | --terraform
#   bash spark-pilot.sh -a | --all
#   bash spark-pilot.sh -h | --help
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/setup-spark-env.sh"
CHECK_SCRIPT="$SCRIPT_DIR/check-versions.sh"
VERSIONS_FILE="$SCRIPT_DIR/versions.properties"

# ── Colours ───────────────────────────────────────────────────
BOLD='\033[1m'; RED='\033[0;31m'; GREEN='\033[0;32m'
YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

log()   { echo -e "${GREEN}[pilot] $*${NC}"; }
warn()  { echo -e "${YELLOW}[pilot] $*${NC}"; }
error() { echo -e "${RED}[pilot] ERROR: $*${NC}" >&2; exit 1; }
step()  { echo -e "\n${BOLD}${CYAN}══ $* ${NC}"; }

# ── Guard: required files ─────────────────────────────────────
require_file() {
  [[ -f "$1" ]] || error "Required file not found: $1"
}

# ── Actions ───────────────────────────────────────────────────
run_update() {
  step "Step 1 of 1 — Version update"
  require_file "$CHECK_SCRIPT"
  bash "$CHECK_SCRIPT" --update
}

run_terraform() {
  step "Step 1 of 1 — Environment setup"
  require_file "$SETUP_SCRIPT"
  require_file "$VERSIONS_FILE"
  [[ $EUID -eq 0 ]] || error "The setup script must be run as root. Use: sudo bash spark-pilot.sh -t"
  bash "$SETUP_SCRIPT"
}

run_all() {
  step "Step 1 of 2 — Version update"
  require_file "$CHECK_SCRIPT"
  bash "$CHECK_SCRIPT" --update
  log "Version update complete."

  step "Step 2 of 2 — Environment setup"
  require_file "$SETUP_SCRIPT"
  require_file "$VERSIONS_FILE"
  [[ $EUID -eq 0 ]] || error "The setup script must be run as root. Use: sudo bash spark-pilot.sh -a"
  bash "$SETUP_SCRIPT"
}

# ── Help ──────────────────────────────────────────────────────
print_help() {
  cat <<EOF

${BOLD}spark-pilot.sh${NC} — Spark Environment Setup Utility

${BOLD}USAGE${NC}
  bash spark-pilot.sh <mode> [options]
  sudo bash spark-pilot.sh <mode> [options]   (required for -t / -a)

${BOLD}MODES${NC}
  ${CYAN}-u,  --update-versions${NC}
        Check each component's download URL for availability,
        discover the latest release, and write updated versions
        to versions.properties. Also produces version-check-report.txt.
        Does NOT require root.

  ${CYAN}-t,  --terraform${NC}
        Run the full environment setup (setup-spark-env.sh).
        Reads component versions from versions.properties.
        Requires root (sudo).

  ${CYAN}-a,  --all${NC}
        Run the version update first, then immediately run the
        full environment setup. Useful for a clean first-time
        install or to ensure you always deploy the latest versions.
        Requires root (sudo).

  ${CYAN}-h,  --help${NC}
        Show this help message.

${BOLD}EXAMPLES${NC}
  # Check and update versions only (no install)
  bash spark-pilot.sh -u

  # Run setup with whatever versions are in versions.properties
  sudo bash spark-pilot.sh -t

  # Update versions, then immediately run setup
  sudo bash spark-pilot.sh -a

${BOLD}FILES${NC}
  versions.properties        Component version config (source of truth)
  check-versions.sh          Version checker / updater
  setup-spark-env.sh         Full environment installer
  version-check-report.txt   Written by -u / -a (plain-text report)

EOF
}

# ── Argument parsing ──────────────────────────────────────────
if [[ $# -eq 0 ]]; then
  print_help
  exit 0
fi

case "$1" in
  -u | --update-versions)
    run_update
    ;;
  -t | --terraform)
    run_terraform
    ;;
  -a | --all)
    run_all
    ;;
  -h | --help)
    print_help
    exit 0
    ;;
  *)
    echo -e "${RED}Unknown option: $1${NC}" >&2
    print_help
    exit 1
    ;;
esac
