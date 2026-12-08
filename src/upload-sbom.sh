#!/usr/bin/env bash
set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=src/lib.sh
source "$ACTION_DIR/lib.sh"

cli_path="${STACKRADAR_CLI_PATH:-}"
sbom_input="${INPUT_SBOM:-}"
sbom_stream="${INPUT_SBOM_STREAM:-}"
api_url="${INPUT_API_URL:-https://stackradar.com}"
dry_run="${INPUT_DRY_RUN:-false}"
fail_on_error="${INPUT_FAIL_ON_ERROR:-true}"
token_override="${INPUT_TOKEN:-}"
oidc_token="${STACKRADAR_SBOM_OIDC_TOKEN:-}"
workspace="${GITHUB_WORKSPACE:-}"
action_ref="${STACKRADAR_ACTION_REF:-}"

unset INPUT_TOKEN
unset STACKRADAR_SBOM_OIDC_TOKEN
# The action always uploads with a token; an Ingest Key in the caller's environment must not change that.
unset STACKRADAR_INGEST_KEY
unset STACKRADAR_INGEST_URL

# The ref is empty for local actions such as `uses: ./`.
export STACKRADAR_INTEGRATION="stackradar-action${action_ref:+@$action_ref}"

sbom_failure() {
  local message="$1"

  write_output "sbom-status" "failed"
  if [ "$fail_on_error" = "false" ]; then
    warn "$message"
    exit 0
  fi

  die "$message"
}

trim() {
  local value="$1"

  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

require_value "STACKRADAR_CLI_PATH" "$cli_path"

# One path per line: paths may contain spaces, and the CLI expands globs itself.
sbom_paths=()
while IFS= read -r line || [ -n "$line" ]; do
  line="$(trim "$line")"
  if [ -n "$line" ]; then
    sbom_paths+=("$line")
  fi
done <<< "$sbom_input"

if [ "${#sbom_paths[@]}" -eq 0 ]; then
  die "sbom must name at least one file, folder or glob."
fi

if ! "$cli_path" sbom upload --help >/dev/null 2>&1; then
  sbom_failure "SBOM upload needs a StackRadar CLI release that includes stackradar sbom upload. Set cli-version to that release or later."
fi

# SBOM paths are relative to the caller's workspace, where their own steps wrote the files.
if [ -n "$workspace" ]; then
  cd "$(to_posix_path "$workspace")"
fi

args=("$cli_path" sbom upload --api-url "$api_url")

if [ -n "$sbom_stream" ]; then
  args+=(--stream "$sbom_stream")
fi

token=""
if [ "$dry_run" = "true" ]; then
  args+=(--dry-run)
else
  if [ -n "$token_override" ]; then
    token="$token_override"
  elif [ -n "$oidc_token" ]; then
    token="$oidc_token"
  else
    sbom_failure "Unable to upload SBOMs without a token. Add permissions: id-token: write, or provide token for non-standard testing."
  fi

  mask_secret "$token"
fi

# After --, a path that starts with - is still a path.
args+=(-- "${sbom_paths[@]}")

if ! output="$(STACKRADAR_TOKEN="$token" "${args[@]}" 2>&1)"; then
  print_cli_output "$output" >&2
  sbom_failure "StackRadar SBOM upload failed."
fi

print_cli_output "$output"

if [ "$dry_run" = "true" ]; then
  write_output "sbom-status" "dry-run"
  exit 0
fi

sbom_upload_id="$(printf '%s\n' "$output" | awk '
  /^SBOM uploaded:/ { found = 1; next }
  found { if (sub(/^[ \t]*upload_id: /, "")) print; exit }
')"
sbom_upload_id="${sbom_upload_id%$'\r'}"

write_output "sbom-upload-id" "$sbom_upload_id"
write_output "sbom-status" "uploaded"
