#!/bin/bash
# =============================================================
# check-versions.sh
# Validates that the versions in versions.properties are still
# available for download. Discovers the latest available release
# for each component, writes a report, and updates the properties
# file with the newest verified versions.
#
# Usage:
#   bash check-versions.sh            # report only, no changes
#   bash check-versions.sh --update   # also write latest versions
#                                       to versions.properties
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSIONS_FILE="$SCRIPT_DIR/versions.properties"
REPORT_FILE="$SCRIPT_DIR/version-check-report.txt"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'
ok()   { echo -e "${GREEN}  [OK]   $*${NC}"; }
warn() { echo -e "${YELLOW}  [WARN] $*${NC}"; }
fail() { echo -e "${RED}  [FAIL] $*${NC}"; }
info() { echo -e "${CYAN}  [INFO] $*${NC}"; }

UPDATE_MODE=false
[[ "${1:-}" == "--update" ]] && UPDATE_MODE=true

# ── Require curl ───────────────────────────────────────────────
if ! command -v curl &>/dev/null; then
  echo "ERROR: curl is required. Install with: apt-get install -y curl" >&2
  exit 1
fi

# ── Load current versions ──────────────────────────────────────
if [[ ! -f "$VERSIONS_FILE" ]]; then
  echo "ERROR: $VERSIONS_FILE not found." >&2
  exit 1
fi

# shellcheck source=versions.properties
source "$VERSIONS_FILE"

# ── Helpers ────────────────────────────────────────────────────

# Returns HTTP status code for a URL (HEAD request, follow redirects).
http_status() {
  curl -s -o /dev/null -w "%{http_code}" --head --location --max-time 20 "$1"
}

# Checks if a URL is reachable (2xx or 3xx).
url_ok() {
  local code
  code=$(http_status "$1")
  [[ "$code" =~ ^[23] ]]
}

# Scrapes an Apache downloads directory listing and returns the highest
# semantic version matching the given prefix (e.g. "hadoop-").
latest_apache_version() {
  local index_url="$1"   # e.g. https://downloads.apache.org/hadoop/common/
  local prefix="$2"      # e.g. "hadoop-"
  curl -s --max-time 20 "$index_url" \
    | grep -oP "(?<=>)${prefix}[0-9]+\.[0-9]+(\.[0-9]+)?(?=/<)" \
    | sed "s/^${prefix}//" \
    | sort -V \
    | tail -1
}

# Returns the latest IntelliJ IDEA Community release version via
# the JetBrains data API (no jq required).
latest_intellij_version() {
  curl -s --max-time 20 \
    "https://data.services.jetbrains.com/products/releases?code=IIC&latest=true&type=release" \
    | grep -oP '"version"\s*:\s*"\K[^"]+' \
    | head -1
}

# ── Per-component check ────────────────────────────────────────
# check_component <name> <current_version> <download_url_of_current> <latest_version>
# Outputs a summary line and sets COMPONENT_STATUS, COMPONENT_LATEST.

declare -A RESULTS   # name -> "current|url_ok|latest"
OVERALL_OK=true

check_component() {
  local name="$1"
  local current="$2"
  local url="$3"
  local latest="$4"

  printf "  %-12s current=%-12s " "$name" "$current"

  local url_status="OK"
  if url_ok "$url"; then
    printf "${GREEN}available${NC}   "
  else
    printf "${RED}UNAVAILABLE${NC} "
    url_status="UNAVAILABLE"
    OVERALL_OK=false
  fi

  if [[ -z "$latest" ]]; then
    latest="(unknown)"
    printf "latest=%-12s\n" "$latest"
  elif [[ "$latest" == "$current" ]]; then
    printf "${GREEN}latest=%-12s (up to date)${NC}\n" "$latest"
  else
    printf "${YELLOW}latest=%-12s (update available)${NC}\n" "$latest"
  fi

  RESULTS["$name"]="${current}|${url_status}|${latest}"
}

# ── Build download URLs ────────────────────────────────────────
HADOOP_URL="https://downloads.apache.org/hadoop/common/hadoop-${HADOOP_VERSION}/hadoop-${HADOOP_VERSION}.tar.gz"
SPARK_URL="https://downloads.apache.org/spark/spark-${SPARK_VERSION}/spark-${SPARK_VERSION}-bin-hadoop3.tgz"
HIVE_URL="https://downloads.apache.org/hive/hive-${HIVE_VERSION}/apache-hive-${HIVE_VERSION}-bin.tar.gz"
INTELLIJ_URL="https://download.jetbrains.com/idea/ideaIC-${INTELLIJ_VERSION}.tar.gz"

# ── Run checks ────────────────────────────────────────────────
echo ""
echo "========================================================"
echo " Spark Environment — Version Availability Check"
echo " $(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "========================================================"
echo ""
echo "Checking download availability and latest versions..."
echo ""

LATEST_HADOOP=$(latest_apache_version "https://downloads.apache.org/hadoop/common/" "hadoop-")
check_component "Hadoop"   "$HADOOP_VERSION"   "$HADOOP_URL"   "$LATEST_HADOOP"

LATEST_SPARK=$(latest_apache_version "https://downloads.apache.org/spark/" "spark-")
check_component "Spark"    "$SPARK_VERSION"    "$SPARK_URL"    "$LATEST_SPARK"

LATEST_HIVE=$(latest_apache_version "https://downloads.apache.org/hive/" "hive-")
check_component "Hive"     "$HIVE_VERSION"     "$HIVE_URL"     "$LATEST_HIVE"

LATEST_INTELLIJ=$(latest_intellij_version)
check_component "IntelliJ" "$INTELLIJ_VERSION" "$INTELLIJ_URL" "$LATEST_INTELLIJ"

echo ""

# ── Summary and recommendations ───────────────────────────────
echo "--------------------------------------------------------"
echo " SUMMARY"
echo "--------------------------------------------------------"
CHANGES_NEEDED=false
RECOMMENDATIONS=()

for name in Hadoop Spark Hive IntelliJ; do
  IFS='|' read -r current url_status latest <<< "${RESULTS[$name]}"

  if [[ "$url_status" == "UNAVAILABLE" ]]; then
    fail "$name $current: download URL is UNAVAILABLE — update versions.properties"
    RECOMMENDATIONS+=("$name: change version from $current to $latest (if available) — current URL is broken")
    CHANGES_NEEDED=true
  elif [[ "$latest" != "(unknown)" && "$latest" != "$current" ]]; then
    warn "$name: newer version available ($current → $latest)"
    RECOMMENDATIONS+=("$name: consider updating from $current to $latest")
    CHANGES_NEEDED=true
  else
    ok "$name $current: OK"
  fi
done

echo ""
if $CHANGES_NEEDED; then
  echo "  Recommended changes to versions.properties:"
  for rec in "${RECOMMENDATIONS[@]}"; do
    echo "    • $rec"
  done
else
  ok "All versions are current and available."
fi

echo ""

# ── Write report file ─────────────────────────────────────────
{
  echo "Spark Environment — Version Check Report"
  echo "Generated: $(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo ""
  echo "Component   Current       URL Status    Latest Available"
  echo "----------  ------------  ------------  ----------------"
  for name in Hadoop Spark Hive IntelliJ; do
    IFS='|' read -r current url_status latest <<< "${RESULTS[$name]}"
    printf "%-10s  %-12s  %-12s  %s\n" "$name" "$current" "$url_status" "$latest"
  done
  echo ""
  if $CHANGES_NEEDED; then
    echo "Recommendations:"
    for rec in "${RECOMMENDATIONS[@]}"; do
      echo "  • $rec"
    done
  else
    echo "All versions are current and available. No action required."
  fi
} > "$REPORT_FILE"

info "Report written to: $REPORT_FILE"

# ── Optionally update versions.properties ─────────────────────
if $UPDATE_MODE; then
  echo ""
  echo "--------------------------------------------------------"
  echo " Updating versions.properties with latest versions..."
  echo "--------------------------------------------------------"

  NOW="$(date '+%Y-%m-%dT%H:%M:%S')"

  # Only update a version if we successfully resolved a latest value.
  update_if_known() {
    local key="$1" latest="$2" current="$3"
    if [[ -n "$latest" && "$latest" != "(unknown)" ]]; then
      if [[ "$latest" != "$current" ]]; then
        sed -i "s/^${key}=.*/${key}=${latest}/" "$VERSIONS_FILE"
        info "  $key: $current → $latest"
      else
        info "  $key: $current (no change)"
      fi
    else
      warn "  $key: latest version unknown — keeping $current"
    fi
  }

  update_if_known "HADOOP_VERSION"  "$LATEST_HADOOP"   "$HADOOP_VERSION"
  update_if_known "SPARK_VERSION"   "$LATEST_SPARK"    "$SPARK_VERSION"
  update_if_known "HIVE_VERSION"    "$LATEST_HIVE"     "$HIVE_VERSION"
  update_if_known "INTELLIJ_VERSION" "$LATEST_INTELLIJ" "$INTELLIJ_VERSION"

  # Stamp the last-verified date
  if grep -q "^LAST_VERIFIED=" "$VERSIONS_FILE"; then
    sed -i "s/^LAST_VERIFIED=.*/LAST_VERIFIED=${NOW}/" "$VERSIONS_FILE"
  else
    echo "LAST_VERIFIED=${NOW}" >> "$VERSIONS_FILE"
  fi

  ok "versions.properties updated. LAST_VERIFIED=$NOW"
else
  echo ""
  info "Run with --update to automatically write latest versions to versions.properties"
fi

echo ""
echo "========================================================"
$OVERALL_OK && echo " All configured download URLs are reachable." \
            || echo " WARNING: One or more download URLs are UNAVAILABLE."
echo "========================================================"
echo ""

# Exit non-zero if any URL is broken so cron/CI can detect failures.
$OVERALL_OK
