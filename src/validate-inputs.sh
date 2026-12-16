#!/usr/bin/env bash
set -euo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=src/lib.sh
source "$ACTION_DIR/lib.sh"

mode="${INPUT_MODE:-bundle-and-upload}"
verify="${INPUT_VERIFY:-strict}"
dry_run="${INPUT_DRY_RUN:-false}"
fail_on_error="${INPUT_FAIL_ON_ERROR:-true}"
api_url="${INPUT_API_URL:-https://stackradar.com}"
sbom="${INPUT_SBOM:-}"
github_event_name="${GITHUB_EVENT_NAME:-}"
github_ref="${GITHUB_REF:-}"
default_branch="${STACKRADAR_DEFAULT_BRANCH:-}"

case "$mode" in
  bundle-and-upload|bundle|upload)
    ;;
  *)
    die "mode must be one of: bundle-and-upload, bundle, upload."
    ;;
esac

case "$verify" in
  strict|checksum|false)
    ;;
  *)
    die "verify must be one of: strict, checksum, false."
    ;;
esac

if ! is_bool "$dry_run"; then
  die "dry-run must be true or false."
fi

if ! is_bool "$fail_on_error"; then
  die "fail-on-error must be true or false."
fi

require_value "api-url" "$api_url"

if [ "$mode" = "upload" ]; then
  require_value "bundle-path" "${INPUT_BUNDLE_PATH:-}"
fi

if [ -n "$sbom" ] && [ -z "$(printf '%s' "$sbom" | tr -d '[:space:]')" ]; then
  die "sbom must name at least one file, folder or glob."
fi

if [ -n "$sbom" ] && [ "$mode" = "bundle" ]; then
  die "sbom cannot be used with mode: bundle, which uploads nothing. Use mode: bundle-and-upload or mode: upload."
fi

# Only the default branch and tags upload SBOMs. A dry run sends nothing, so it is never skipped.
# The event comes first: pull_request_target runs carry the base branch as their ref.
if [ -n "$sbom" ] && [ "$dry_run" != "true" ]; then
  sbom_skip_notice=""
  case "$github_event_name" in
    pull_request|pull_request_target)
      sbom_skip_notice="SBOM upload is skipped on pull request events."
      ;;
    merge_group)
      sbom_skip_notice="SBOM upload is skipped on merge queue runs."
      ;;
    *)
      if [ -n "$default_branch" ] && [[ "$github_ref" == refs/heads/* ]] &&
        [ "$github_ref" != "refs/heads/$default_branch" ]; then
        sbom_skip_notice="SBOM upload is skipped on branch ${github_ref#refs/heads/}: only the default branch ($default_branch) and tags upload SBOMs."
      fi
      ;;
  esac

  if [ -n "$sbom_skip_notice" ]; then
    # The runner decodes percent sequences in notices, and a branch name may contain them.
    printf '::notice::%s\n' "${sbom_skip_notice//%/%25}"
    write_output "sbom-skip" "true"
  fi
fi

if [ "$verify" = "false" ]; then
  warn "CLI release verification is disabled. This is not recommended."
fi
