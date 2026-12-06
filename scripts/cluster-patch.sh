#!/usr/bin/env bash
# Patch the cluster in sequence: OS packages (os-upgrade.yml), then k3s (k3s-upgrade.yml).
# Wraps ~/bin/k3s-ansible. Stops on the first failure.
#
# Usage:
#   scripts/cluster-patch.sh [--limit HOSTS] [--master] [--k3s-version VERSION] [--check] [--yes]
#
#   --limit HOSTS         restrict both playbooks (use a canary first: --limit node01)
#   --master              include the control plane (-e upgrade_master=true)
#   --k3s-version VER     target k3s version, e.g. v1.35.6+k3s1; without it only the OS is patched
#   --check               dry run (ansible --check)
#   --yes                 skip the confirmation prompt
#
# Order for a full run: control plane first, then a canary worker, then the rest:
#   scripts/cluster-patch.sh --limit master01 --master --k3s-version v1.35.6+k3s1
#   scripts/cluster-patch.sh --limit node01 --k3s-version v1.35.6+k3s1
#   scripts/cluster-patch.sh --k3s-version v1.35.6+k3s1

set -euo pipefail

limit=""
master=false
k3s_version=""
check=false
yes=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --limit) limit="${2:?--limit needs a value}"; shift 2 ;;
    --master) master=true; shift ;;
    --k3s-version) k3s_version="${2:?--k3s-version needs a value}"; shift 2 ;;
    --check) check=true; shift ;;
    --yes) yes=true; shift ;;
    -h|--help) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ -n "$k3s_version" && ! "$k3s_version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+\+k3s[0-9]+$ ]]; then
  echo "Invalid --k3s-version '$k3s_version' (expected vX.Y.Z+k3sN)" >&2
  exit 2
fi

args=()
[[ -n "$limit" ]] && args+=(--limit "$limit")
[[ "$master" == true ]] && args+=(-e upgrade_master=true)
[[ "$check" == true ]] && args+=(--check)

echo "Plan:"
echo "  1. os-upgrade.yml   ${args[*]:-}"
if [[ -n "$k3s_version" ]]; then
  echo "  2. k3s-upgrade.yml  ${args[*]:-} -e k3s_version=$k3s_version"
else
  echo "  2. k3s-upgrade.yml  (skipped, no --k3s-version)"
fi
[[ "$master" == true ]] && echo "Control plane included: take a backup first (scripts/lyrion-backup.sh on the NAS)."

if [[ "$yes" != true && "$check" != true ]]; then
  read -r -p "Continue? [y/N] " answer
  [[ "$answer" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 1; }
fi

# Unlock Bitwarden once and export the session so both playbook runs reuse it (no second prompt).
if ! bw status 2>/dev/null | grep -q '"status":"unlocked"'; then
  for attempt in 1 2 3; do
    if BW_SESSION=$(bw unlock --raw) && [[ -n "$BW_SESSION" ]]; then
      export BW_SESSION
      break
    fi
    echo "Unlock failed (attempt $attempt/3)" >&2
    [[ $attempt -eq 3 ]] && exit 1
  done
fi

k3s-ansible os-upgrade.yml "${args[@]}"

if [[ -n "$k3s_version" ]]; then
  k3s-ansible k3s-upgrade.yml "${args[@]}" -e "k3s_version=$k3s_version"
fi

echo "Done. If k3s was upgraded, set k3s_version in ~/k3s-site.yml to $k3s_version."
