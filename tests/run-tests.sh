#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_ROOT="${TMPDIR:-/tmp}/stackradar-action-tests"

unset GITHUB_EVENT_NAME
unset GITHUB_EVENT_PATH
unset GITHUB_REF
unset GITHUB_REPOSITORY
unset GITHUB_SERVER_URL
unset GITHUB_SHA
unset GITHUB_STEP_SUMMARY
unset STACKRADAR_DEFAULT_BRANCH

pass_count=0

fail() {
  echo "not ok - $1" >&2
  exit 1
}

ok() {
  pass_count=$((pass_count + 1))
  echo "ok $pass_count - $1"
}

reset_tmp() {
  rm -rf "$TMP_ROOT"
  mkdir -p "$TMP_ROOT/bin" "$TMP_ROOT/work" "$TMP_ROOT/out"
}

write_fake_cli() {
  local path="$TMP_ROOT/bin/stackradar"
  cat >"$path" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

echo "$*" >> "${FAKE_CLI_LOG:?}"
if [ -n "${FAKE_INTEGRATION_LOG:-}" ]; then
  printf '%s %s\n' "$1" "${STACKRADAR_INTEGRATION-<unset>}" >> "$FAKE_INTEGRATION_LOG"
fi

case "$1" in
  version)
    echo "stackradar 9.8.7 (commit test, built now)"
    ;;
  bundle)
    output=""
    allow_empty="0"
    while [ "$#" -gt 0 ]; do
      if [ "$1" = "--output" ]; then
        shift
        output="$1"
      fi
      if [ "$1" = "--allow-empty" ]; then
        allow_empty="1"
      fi
      shift || true
    done
    if [ "${FAKE_BUNDLE_FAIL:-}" = "1" ]; then
      echo "no supported dependency files found" >&2
      exit 2
    fi
    if [ "${FAKE_BUNDLE_EMPTY:-}" = "1" ] && [ "$allow_empty" != "1" ]; then
      echo "no supported dependency files found" >&2
      exit 2
    fi
    mkdir -p "$(dirname "$output")"
    printf "bundle-bytes" > "$output"
    echo "Bundle:"
    echo "  output: $output"
    echo "  sha256: fake-sha"
    ;;
  upload)
    dry_run="0"
    for arg in "$@"; do
      if [ "$arg" = "--dry-run" ]; then
        dry_run="1"
      fi
    done
    if [ "$dry_run" = "1" ]; then
      echo "Upload dry run:"
      echo "  status: dry-run"
      if [ -n "${FAKE_DRY_RUN_URL:-}" ]; then
        printf '  url: %s\n' "$FAKE_DRY_RUN_URL"
      fi
      exit 0
    fi
    if [ -n "${FAKE_TOKEN_LOG:-}" ]; then
      printf '%s\n' "${STACKRADAR_TOKEN:-}" > "$FAKE_TOKEN_LOG"
    fi
    if [ "${FAKE_UPLOAD_FAIL:-}" = "1" ]; then
      echo "initialize upload failed with HTTP 403: denied" >&2
      exit 3
    fi
    echo "Bundle uploaded:"
    echo "  upload_id: run-123"
    echo "  artifact_id: artifact-456"
    echo "  status: processing"
    if [ -n "${FAKE_UPLOAD_URL:-}" ]; then
      printf '  url: %s\n' "$FAKE_UPLOAD_URL"
    fi
    ;;
  sbom)
    if [ "${FAKE_SBOM_UNSUPPORTED:-}" = "1" ]; then
      echo 'Error: unknown command "sbom" for "stackradar"' >&2
      exit 1
    fi
    shift
    if [ "${1:-}" != "upload" ]; then
      echo "unexpected sbom command: $*" >&2
      exit 99
    fi
    shift
    if [ "${1:-}" = "--help" ]; then
      echo "Upload SBOM files into a stream"
      exit 0
    fi
    if [ -n "${FAKE_SBOM_ARGS_LOG:-}" ]; then
      printf '%s\n' "$@" > "$FAKE_SBOM_ARGS_LOG"
    fi
    if [ -n "${FAKE_SBOM_CWD_LOG:-}" ]; then
      pwd > "$FAKE_SBOM_CWD_LOG"
    fi
    if [ -n "${FAKE_TOKEN_LOG:-}" ]; then
      printf '%s\n' "${STACKRADAR_TOKEN:-}" > "$FAKE_TOKEN_LOG"
    fi
    if [ -n "${FAKE_SBOM_ENV_LOG:-}" ]; then
      printf 'ingest_key=%s\n' "${STACKRADAR_INGEST_KEY-<unset>}" > "$FAKE_SBOM_ENV_LOG"
    fi
    for arg in "$@"; do
      if [ "$arg" = "--dry-run" ]; then
        echo "SBOM upload dry run:"
        echo "  stream: radar"
        echo "  status: dry-run"
        exit 0
      fi
    done
    if [ "${FAKE_SBOM_FAIL:-}" = "1" ]; then
      echo "SBOM upload failed with HTTP 422: invalid SBOM" >&2
      exit 3
    fi
    echo "SBOM uploaded:"
    echo "  upload_id: sbom-789"
    echo "  status: processing"
    echo "  stream: radar"
    echo "  files: 2"
    ;;
  *)
    echo "unexpected command: $*" >&2
    exit 99
    ;;
esac
SH
  chmod +x "$path"
}

create_fixture_repository() {
  local source="$TMP_ROOT/repository"
  local origin="$TMP_ROOT/origin.git"

  git init --quiet "$source"
  git -C "$source" config user.email "tests@stackradar.com"
  git -C "$source" config user.name "StackRadar Tests"

  printf '%s\n' '{"name":"fixture"}' >"$source/package-old.json"
  printf '%s\n' '{"lockfileVersion":3,"packages":{}}' >"$source/package-lock.json"
  git -C "$source" add package-old.json package-lock.json
  git -C "$source" commit --quiet -m "base"
  FIXTURE_BASE_SHA="$(git -C "$source" rev-parse HEAD)"

  mv "$source/package-old.json" "$source/package.json"
  rm "$source/package-lock.json"
  mkdir -p "$source/packages/web" "$source/vendored"
  printf '%s\n' 'lockfileVersion: 9' >"$source/packages/web/pnpm-lock.yaml"
  printf '%s\n' '# yarn lockfile v1' >"$source/vendored/yarn.lock"
  printf '%s\n' 'vendored/ export-ignore' >"$source/.gitattributes"
  git -C "$source" add --all
  git -C "$source" commit --quiet -m "head"
  FIXTURE_HEAD_SHA="$(git -C "$source" rev-parse HEAD)"
  FIXTURE_MERGE_SHA="$(printf '%s\n' 'merge' | git -C "$source" commit-tree "${FIXTURE_HEAD_SHA}^{tree}" -p "$FIXTURE_BASE_SHA" -p "$FIXTURE_HEAD_SHA")"

  git clone --bare --quiet "$source" "$origin"
  git --git-dir="$origin" update-ref refs/pull/42/merge "$FIXTURE_MERGE_SHA"
  FIXTURE_ORIGIN="$origin"
}

create_deletion_only_fixture_repository() {
  local source="$TMP_ROOT/deletion-repository"
  local origin="$TMP_ROOT/deletion-origin.git"

  git init --quiet "$source"
  git -C "$source" config user.email "tests@stackradar.com"
  git -C "$source" config user.name "StackRadar Tests"

  printf '%s\n' '{"lockfileVersion":3,"packages":{}}' >"$source/package-lock.json"
  printf '%s\n' '# Fixture' >"$source/README.md"
  git -C "$source" add package-lock.json README.md
  git -C "$source" commit --quiet -m "base"
  FIXTURE_BASE_SHA="$(git -C "$source" rev-parse HEAD)"

  rm "$source/package-lock.json"
  git -C "$source" add --all
  git -C "$source" commit --quiet -m "delete lockfile"
  FIXTURE_HEAD_SHA="$(git -C "$source" rev-parse HEAD)"
  FIXTURE_MERGE_SHA="$(printf '%s\n' 'merge' | git -C "$source" commit-tree "${FIXTURE_HEAD_SHA}^{tree}" -p "$FIXTURE_BASE_SHA" -p "$FIXTURE_HEAD_SHA")"

  git clone --bare --quiet "$source" "$origin"
  git --git-dir="$origin" update-ref refs/pull/42/merge "$FIXTURE_MERGE_SHA"
  FIXTURE_ORIGIN="$origin"
}

run_with_outputs() {
  local script="$1"
  shift
  local output="$TMP_ROOT/out/github-output"
  local envfile="$TMP_ROOT/out/github-env"
  local summary="$TMP_ROOT/out/github-step-summary"
  : >"$output"
  : >"$envfile"
  : >"$summary"
  GITHUB_OUTPUT="$output" GITHUB_ENV="$envfile" GITHUB_STEP_SUMMARY="$summary" "$script" "$@"
}

assert_output_contains() {
  local expected="$1"
  grep -Fq "$expected" "$TMP_ROOT/out/github-output" || {
    echo "GITHUB_OUTPUT:" >&2
    cat "$TMP_ROOT/out/github-output" >&2
    fail "expected GITHUB_OUTPUT to contain $expected"
  }
}

assert_output_matches() {
  local pattern="$1"
  grep -Eq "$pattern" "$TMP_ROOT/out/github-output" || {
    echo "GITHUB_OUTPUT:" >&2
    cat "$TMP_ROOT/out/github-output" >&2
    fail "expected GITHUB_OUTPUT to match $pattern"
  }
}

assert_summary_empty() {
  if [ -s "$TMP_ROOT/out/github-step-summary" ]; then
    echo "GITHUB_STEP_SUMMARY:" >&2
    cat "$TMP_ROOT/out/github-step-summary" >&2
    fail "expected GITHUB_STEP_SUMMARY to be empty"
  fi
}

assert_no_url_output() {
  if grep -q '^url=' "$TMP_ROOT/out/github-output"; then
    echo "GITHUB_OUTPUT:" >&2
    cat "$TMP_ROOT/out/github-output" >&2
    fail "expected no url output"
  fi
}

run_fake_upload() {
  printf "bundle-bytes" >"$TMP_ROOT/work/stackradar.zip"
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_OIDC_TOKEN="oidc-token" \
    INPUT_MODE="upload" \
    INPUT_PATH="." \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"
}

test_validate_rejects_bad_mode() {
  reset_tmp
  if INPUT_MODE="scan" \
    INPUT_VERIFY="strict" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_API_URL="https://stackradar.com" \
    "$ROOT/src/validate-inputs.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "validate-inputs should reject invalid mode"
  fi
  grep -Fq "mode must be one of" "$TMP_ROOT/stderr" || fail "invalid mode error was unclear"
  ok "validate-inputs rejects invalid mode"
}

test_prepare_pull_request_uses_isolated_exact_head() {
  reset_tmp
  create_fixture_repository
  local workspace="$TMP_ROOT/caller-workspace"
  mkdir -p "$workspace"
  printf '%s\n' "caller state" >"$workspace/sentinel.txt"

  cat >"$TMP_ROOT/event.json" <<JSON
{
  "repository": {"id": 20002, "full_name": "acme/radar", "default_branch": "main"},
  "pull_request": {
    "number": 42,
    "head": {"sha": "$FIXTURE_HEAD_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}},
    "base": {"sha": "$FIXTURE_BASE_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}}
  }
}
JSON

  GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$FIXTURE_MERGE_SHA" \
    GITHUB_WORKSPACE="$workspace" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="." \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout"

  local prepared_path prepared_repository_root prepared_git_dir checkout_root
  prepared_path="$(sed -n 's/^path=//p' "$TMP_ROOT/out/github-output")"
  prepared_repository_root="$(sed -n 's/^repository-root=//p' "$TMP_ROOT/out/github-output")"
  prepared_git_dir="$(sed -n 's/^git-dir=//p' "$TMP_ROOT/out/github-output")"
  checkout_root="$(sed -n 's/^checkout-root=//p' "$TMP_ROOT/out/github-output")"

  test -f "$prepared_path/package.json" || fail "prepared PR source did not contain the exact head tree"
  test -f "$prepared_path/packages/web/pnpm-lock.yaml" || fail "prepared PR source omitted a head dependency file"
  test ! -e "$prepared_path/package-lock.json" || fail "prepared PR source retained a file deleted at the head"
  test "$(git -C "$prepared_repository_root" rev-parse HEAD)" = "$FIXTURE_MERGE_SHA" || fail "prepared source did not expose the analyzed Git merge commit"
  test "$(cat "$workspace/sentinel.txt")" = "caller state" || fail "preparing PR source modified the caller workspace"
  test "$(find "$workspace" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = "1" || fail "preparing PR source added files to the caller workspace"

  if git --git-dir="$prepared_git_dir" rev-parse --verify --quiet refs/stackradar/base >/dev/null; then
    fail "PR preparation fetched base code even though collection comparison is server-side"
  fi

  RUNNER_TEMP="$TMP_ROOT/runner" \
    STACKRADAR_CHECKOUT_ROOT="$checkout_root" \
    "$ROOT/src/cleanup-repository.sh"
  test ! -e "$checkout_root" || fail "prepared repository was not cleaned up"

  ok "prepare repository isolates only the attested PR revision"
}

test_prepare_push_uses_event_commit_without_workspace_checkout() {
  reset_tmp
  create_fixture_repository
  local workspace="$TMP_ROOT/empty-workspace"
  mkdir -p "$workspace"

  GITHUB_EVENT_NAME="push" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$FIXTURE_HEAD_SHA" \
    GITHUB_WORKSPACE="$workspace" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="packages/web" \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout"

  local prepared_path
  prepared_path="$(sed -n 's/^path=//p' "$TMP_ROOT/out/github-output")"
  test -f "$prepared_path/pnpm-lock.yaml" || fail "push preparation did not scan the requested path at GITHUB_SHA"
  assert_output_contains "scope=packages/web"
  test -z "$(find "$workspace" -mindepth 1 -maxdepth 1 -print -quit)" || fail "push preparation modified the caller workspace"

  ok "prepare repository fetches the push commit without a workspace checkout"
}

test_prepare_repository_skips_fork_pull_requests() {
  reset_tmp
  cat >"$TMP_ROOT/event.json" <<'JSON'
{
  "repository": {"id": 20002, "full_name": "acme/radar"},
  "pull_request": {
    "head": {"sha": "cccccccccccccccccccccccccccccccccccccccc", "repo": {"id": 30003, "full_name": "contributor/radar"}},
    "base": {"sha": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "repo": {"id": 20002, "full_name": "acme/radar"}}
  }
}
JSON

  GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    GITHUB_REPOSITORY="acme/radar" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="." \
    run_with_outputs "$ROOT/src/prepare-repository.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"

  assert_output_contains "skip=true"
  assert_output_contains "status=skipped"
  test ! -d "$TMP_ROOT/runner" || fail "fork PR preparation should not create a checkout"

  ok "prepare repository skips fork pull requests"
}

test_prepare_materializes_export_ignored_paths() {
  reset_tmp
  create_fixture_repository
  local workspace="$TMP_ROOT/empty-workspace"
  mkdir -p "$workspace"

  GITHUB_EVENT_NAME="push" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$FIXTURE_HEAD_SHA" \
    GITHUB_WORKSPACE="$workspace" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="." \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout"

  local prepared_path
  prepared_path="$(sed -n 's/^path=//p' "$TMP_ROOT/out/github-output")"

  test -f "$prepared_path/vendored/yarn.lock" ||
    fail "preparation dropped a dependency file marked export-ignore in .gitattributes"
  test -f "$prepared_path/packages/web/pnpm-lock.yaml" ||
    fail "preparation omitted a tracked dependency file"

  ok "prepare repository materializes export-ignored dependency files"
}

test_prepare_does_not_fetch_pull_request_base() {
  reset_tmp
  create_fixture_repository
  local missing_base="dddddddddddddddddddddddddddddddddddddddd"

  cat >"$TMP_ROOT/event.json" <<JSON
{
  "repository": {"id": 20002, "full_name": "acme/radar", "default_branch": "main"},
  "pull_request": {
    "number": 42,
    "head": {"sha": "$FIXTURE_HEAD_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}},
    "base": {"sha": "$missing_base", "repo": {"id": 20002, "full_name": "acme/radar"}}
  }
}
JSON

  GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$FIXTURE_MERGE_SHA" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="." \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"

  assert_output_contains "skip=false"

  local prepared_path prepared_git_dir
  prepared_path="$(sed -n 's/^path=//p' "$TMP_ROOT/out/github-output")"
  prepared_git_dir="$(sed -n 's/^git-dir=//p' "$TMP_ROOT/out/github-output")"

  test -f "$prepared_path/package.json" ||
    fail "the attested pull request revision was not materialized"
  if git --git-dir="$prepared_git_dir" rev-parse --verify --quiet refs/stackradar/base >/dev/null; then
    fail "an unreachable base commit should leave no base ref"
  fi

  ok "prepare repository does not fetch pull request base code"
}

test_prepare_rerun_fetches_attested_sha_after_merge_ref_moves() {
  reset_tmp
  create_fixture_repository
  local attested_merge_sha="$FIXTURE_MERGE_SHA"
  local rebuilt_merge_sha

  # GitHub serves any commit by SHA; a local origin must opt in explicitly.
  git --git-dir="$FIXTURE_ORIGIN" config uploadpack.allowAnySHA1InWant true
  rebuilt_merge_sha="$(printf '%s\n' 'rebuilt merge' | git --git-dir="$FIXTURE_ORIGIN" -c user.email="tests@stackradar.com" -c user.name="StackRadar Tests" commit-tree "${FIXTURE_HEAD_SHA}^{tree}" -p "$FIXTURE_BASE_SHA" -p "$FIXTURE_HEAD_SHA")"
  git --git-dir="$FIXTURE_ORIGIN" update-ref refs/pull/42/merge "$rebuilt_merge_sha"

  cat >"$TMP_ROOT/event.json" <<JSON
{
  "repository": {"id": 20002, "full_name": "acme/radar", "default_branch": "main"},
  "pull_request": {
    "number": 42,
    "head": {"sha": "$FIXTURE_HEAD_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}},
    "base": {"sha": "$FIXTURE_BASE_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}}
  }
}
JSON

  GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$attested_merge_sha" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="." \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr" ||
    fail "re-run with a moved merge ref should still prepare the attested revision"

  local prepared_repository_root
  prepared_repository_root="$(sed -n 's/^repository-root=//p' "$TMP_ROOT/out/github-output")"
  test "$(git -C "$prepared_repository_root" rev-parse HEAD)" = "$attested_merge_sha" ||
    fail "re-run did not prepare the attested merge commit"

  ok "prepare repository re-run fetches the attested SHA after the merge ref moves"
}

test_prepare_fail_on_error_false_suppresses_fetch_failure() {
  reset_tmp
  create_fixture_repository
  local missing_head="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"

  if GITHUB_EVENT_NAME="push" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$missing_head" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="." \
    INPUT_FAIL_ON_ERROR="true" \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "an unfetchable analyzed commit should fail when fail-on-error is true"
  fi

  GITHUB_EVENT_NAME="push" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$missing_head" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="." \
    INPUT_FAIL_ON_ERROR="false" \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr" ||
    fail "fail-on-error false should suppress an unfetchable analyzed commit"

  assert_output_contains "skip=true"
  assert_output_contains "status=prepare-failed"
  test -z "$(find "$TMP_ROOT/runner" -mindepth 1 -maxdepth 1 -print -quit)" ||
    fail "a failed preparation left its partial checkout behind"

  ok "prepare repository honors fail-on-error for fetch failures"
}

test_cleanup_rejects_unexpected_path() {
  reset_tmp
  printf '%s\n' "keep" >"$TMP_ROOT/work/sentinel.txt"

  if RUNNER_TEMP="$TMP_ROOT/runner" \
    STACKRADAR_CHECKOUT_ROOT="$TMP_ROOT/work" \
    "$ROOT/src/cleanup-repository.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "cleanup should reject a path outside its temporary checkout pattern"
  fi

  test -f "$TMP_ROOT/work/sentinel.txt" || fail "cleanup removed an unexpected path"
  grep -Fq "Refusing to clean an unexpected repository checkout path" "$TMP_ROOT/stderr" || fail "unsafe cleanup rejection was unclear"

  ok "cleanup rejects unexpected paths"
}

test_cleanup_rejects_traversal_out_of_runner_temp() {
  reset_tmp
  mkdir -p "$TMP_ROOT/runner/stackradar-source.abc123"
  printf '%s\n' "keep" >"$TMP_ROOT/work/sentinel.txt"

  if RUNNER_TEMP="$TMP_ROOT/runner" \
    STACKRADAR_CHECKOUT_ROOT="$TMP_ROOT/runner/stackradar-source.abc123/../../work" \
    "$ROOT/src/cleanup-repository.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "cleanup should reject a checkout path that traverses out of RUNNER_TEMP"
  fi

  test -f "$TMP_ROOT/work/sentinel.txt" || fail "cleanup followed .. out of RUNNER_TEMP and removed an unrelated path"
  grep -Fq "Refusing to clean an unexpected repository checkout path" "$TMP_ROOT/stderr" || fail "unsafe cleanup rejection was unclear"

  ok "cleanup rejects traversal out of RUNNER_TEMP"
}

test_request_oidc_masks_token() {
  reset_tmp
  local response="$TMP_ROOT/oidc-response.json"
  printf '{"value":"header.payload.signature"}' >"$response"
  cat >"$TMP_ROOT/bin/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
cat "${FAKE_OIDC_RESPONSE:?}"
SH
  chmod +x "$TMP_ROOT/bin/curl"
  PATH="$TMP_ROOT/bin:$PATH" \
    ACTIONS_ID_TOKEN_REQUEST_TOKEN="request-token" \
    ACTIONS_ID_TOKEN_REQUEST_URL="https://token.actions.githubusercontent.com/id" \
    INPUT_OIDC_AUDIENCE="stackradar.com" \
    FAKE_OIDC_RESPONSE="$response" \
    run_with_outputs "$ROOT/src/request-oidc-token.sh" >"$TMP_ROOT/stdout"

  grep -Fq "::add-mask::header.payload.signature" "$TMP_ROOT/stdout" || fail "OIDC token was not masked"
  assert_output_contains "token=header.payload.signature"
  ok "request-oidc-token masks and outputs token"
}

test_run_bundle_mode_does_not_upload() {
  reset_tmp
  write_fake_cli
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    INPUT_MODE="bundle" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE=$'vendor/**\nnode_modules/**' \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  grep -Fq "bundle --path $TMP_ROOT/work --output $TMP_ROOT/work/stackradar.zip --exclude vendor/** --exclude node_modules/**" "$TMP_ROOT/cli.log" || fail "bundle command was not called with expected args"
  if grep -Fq "upload" "$TMP_ROOT/cli.log"; then
    fail "bundle mode should not call upload"
  fi
  assert_output_contains "status=bundled"
  ok "bundle mode only bundles"
}

test_run_upload_mode_uses_oidc_token_and_masks_it() {
  reset_tmp
  write_fake_cli
  printf "bundle-bytes" >"$TMP_ROOT/work/stackradar.zip"
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_TOKEN_LOG="$TMP_ROOT/token.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_OIDC_TOKEN="oidc-token" \
    INPUT_MODE="upload" \
    INPUT_PATH="." \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  grep -Fq "::add-mask::oidc-token" "$TMP_ROOT/stdout" || fail "OIDC upload token was not masked"
  grep -Fq "upload $TMP_ROOT/work/stackradar.zip --api-url https://stackradar.com" "$TMP_ROOT/cli.log" || fail "upload command did not call CLI upload"
  if grep -Fq -- "--token" "$TMP_ROOT/cli.log"; then
    fail "upload token should not be passed as a CLI argument"
  fi
  grep -Fxq "oidc-token" "$TMP_ROOT/token.log" || fail "OIDC token was not passed through STACKRADAR_TOKEN"
  assert_output_contains "upload-id=run-123"
  assert_output_contains "artifact-id=artifact-456"
  assert_output_contains "status=processing"
  ok "upload mode uses OIDC token"
}

test_run_upload_mode_uses_input_token_without_cli_argument() {
  reset_tmp
  write_fake_cli
  printf "bundle-bytes" >"$TMP_ROOT/work/stackradar.zip"
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_TOKEN_LOG="$TMP_ROOT/token.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_OIDC_TOKEN="" \
    INPUT_MODE="upload" \
    INPUT_PATH="." \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="static-token" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  grep -Fq "::add-mask::static-token" "$TMP_ROOT/stdout" || fail "input upload token was not masked"
  if grep -Fq -- "--token" "$TMP_ROOT/cli.log"; then
    fail "input token should not be passed as a CLI argument"
  fi
  grep -Fxq "static-token" "$TMP_ROOT/token.log" || fail "input token was not passed through STACKRADAR_TOKEN"
  ok "upload mode uses input token without CLI argument"
}

test_run_upload_writes_url_output_and_summary_link() {
  reset_tmp
  write_fake_cli
  local url="https://stackradar.com/organizations/acme/projects/web"

  FAKE_UPLOAD_URL="$url" run_fake_upload

  grep -Fxq "url=$url" "$TMP_ROOT/out/github-output" || fail "url output was not written"
  grep -Fxq "[View in StackRadar]($url)" "$TMP_ROOT/out/github-step-summary" || fail "job summary did not link to StackRadar"
  assert_output_contains "status=processing"
  ok "upload writes the StackRadar link to the url output and job summary"
}

test_run_upload_without_url_line_writes_neither() {
  reset_tmp
  write_fake_cli

  run_fake_upload

  assert_no_url_output
  assert_summary_empty
  assert_output_contains "upload-id=run-123"
  assert_output_contains "status=processing"
  ok "upload without a url line writes no url output or summary"
}

test_run_upload_strips_carriage_return_from_url() {
  reset_tmp
  write_fake_cli
  local url="https://stackradar.com/organizations/acme/projects/web"

  FAKE_UPLOAD_URL="$url"$'\r' run_fake_upload

  grep -Fxq "url=$url" "$TMP_ROOT/out/github-output" || fail "url output kept a carriage return"
  grep -Fxq "[View in StackRadar]($url)" "$TMP_ROOT/out/github-step-summary" || fail "job summary kept a carriage return"
  ok "upload strips a carriage return from the url line"
}

test_run_upload_skips_summary_for_unsafe_url() {
  local url
  local urls=(
    "javascript:alert(1)"
    "https://stackradar.com/x)[click](https://example.com"
    "https://stackradar.com/a b"
    "https://stackradar.com/<script>"
    "ftp://stackradar.com/file"
  )

  for url in "${urls[@]}"; do
    reset_tmp
    write_fake_cli

    FAKE_UPLOAD_URL="$url" run_fake_upload

    grep -Fxq "url=$url" "$TMP_ROOT/out/github-output" || fail "url output was not written for $url"
    assert_summary_empty
  done
  ok "upload keeps unsafe links out of the job summary"
}

test_run_upload_ignores_lines_that_only_contain_url() {
  reset_tmp
  write_fake_cli

  cat >"$TMP_ROOT/bin/stackradar" <<'SH'
#!/usr/bin/env bash
echo "Bundle uploaded:"
echo "  upload_id: run-123"
echo "  url: https://example.com/before-status" >&2
echo "  status: processing"
echo "  note: see url: https://example.com"
echo "  status_url: https://example.com"
SH
  chmod +x "$TMP_ROOT/bin/stackradar"

  run_fake_upload

  assert_no_url_output
  assert_summary_empty
  ok "upload reads the link only from a url line"
}

test_run_upload_ignores_url_line_not_after_status() {
  reset_tmp
  write_fake_cli

  cat >"$TMP_ROOT/bin/stackradar" <<'SH'
#!/usr/bin/env bash
echo "Bundle uploaded:"
echo "  upload_id: run-123"
echo "  status: processing"
echo "warning: retrying request" >&2
echo "  url: https://example.com/after-warning"
SH
  chmod +x "$TMP_ROOT/bin/stackradar"

  run_fake_upload

  assert_no_url_output
  assert_summary_empty
  ok "upload reads the link only from the line after status"
}

test_run_upload_succeeds_when_summary_write_fails() {
  reset_tmp
  write_fake_cli
  local url="https://stackradar.com/organizations/acme/projects/web"
  local output="$TMP_ROOT/out/github-output"
  : >"$output"
  printf "bundle-bytes" >"$TMP_ROOT/work/stackradar.zip"

  FAKE_UPLOAD_URL="$url" \
    FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_OIDC_TOKEN="oidc-token" \
    INPUT_MODE="upload" \
    INPUT_PATH="." \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    GITHUB_OUTPUT="$output" \
    GITHUB_STEP_SUMMARY="$TMP_ROOT/missing/summary.md" \
    "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr" \
    || fail "a failed job summary write failed the upload"

  grep -Fxq "url=$url" "$output" || fail "url output was not written"
  grep -Fq "::warning::Unable to write the job summary." "$TMP_ROOT/stderr" || fail "failed job summary write was not reported"
  ok "upload succeeds when the job summary cannot be written"
}

test_zip_helpers_fall_back_to_windows_tar() {
  reset_tmp
  mkdir -p "$TMP_ROOT/empty" "$TMP_ROOT/windows/System32"
  cat >"$TMP_ROOT/windows/System32/tar.exe" <<'SH'
#!/bin/bash
printf '%s\n' "$*"
exit "${FAKE_TAR_STATUS:-0}"
SH
  chmod +x "$TMP_ROOT/windows/System32/tar.exe"
  cat >"$TMP_ROOT/unpack.sh" <<'SH'
set -euo pipefail
source "$1"
extract_zip cli.zip bin
read_zip_entry bundle.zip manifest.json
SH

  PATH="$TMP_ROOT/empty" RUNNER_OS="Windows" SYSTEMROOT="$TMP_ROOT/windows" \
    "$BASH" "$TMP_ROOT/unpack.sh" "$ROOT/src/lib.sh" >"$TMP_ROOT/stdout"
  printf '%s\n' "-xf cli.zip -C bin" "-xOf bundle.zip manifest.json" | cmp -s - "$TMP_ROOT/stdout" ||
    fail "ZIP helpers did not use the Windows tar without unzip"

  if PATH="$TMP_ROOT/empty" RUNNER_OS="Windows" SYSTEMROOT="$TMP_ROOT/windows" FAKE_TAR_STATUS="1" \
    "$BASH" "$TMP_ROOT/unpack.sh" "$ROOT/src/lib.sh" >"$TMP_ROOT/stdout"; then
    fail "ZIP helpers should fail when the Windows tar fails"
  fi

  if PATH="$TMP_ROOT/empty" RUNNER_OS="Linux" SYSTEMROOT="$TMP_ROOT/windows" \
    "$BASH" "$TMP_ROOT/unpack.sh" "$ROOT/src/lib.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "ZIP helpers should not use the Windows tar on Linux"
  fi
  grep -Fq "unzip is required but was not found on PATH." "$TMP_ROOT/stderr" || fail "missing unzip error was unclear"
  ok "ZIP archives are read with the Windows tar when unzip is missing"
}

test_default_branch_run_attaches_inventory_collection() {
  reset_tmp
  write_fake_cli

  cat >"$TMP_ROOT/bin/unzip" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"files":[{"path":"packages/web/pnpm-lock.yaml"}]}'
SH
  chmod +x "$TMP_ROOT/bin/unzip"

  PATH="$TMP_ROOT/bin:$PATH" \
    FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_REPOSITORY_ROOT="$TMP_ROOT/work" \
    STACKRADAR_SCAN_SCOPE="packages/web" \
    STACKRADAR_OIDC_TOKEN="oidc-token" \
    GITHUB_EVENT_NAME="push" \
    INPUT_MODE="bundle-and-upload" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  local context_path
  context_path="$(awk '{for (i = 1; i <= NF; i++) if ($i == "--context-file") { print $(i + 1); exit }}' "$TMP_ROOT/cli.log")"
  test "$(jq -r '.purpose' "$context_path")" = "inventory" || fail "default-branch upload purpose was not inventory"
  test "$(jq -r '.collection.scope' "$context_path")" = "packages/web" || fail "default-branch collection scope was not attached"
  test "$(jq -r '.collection.expected_paths[0]' "$context_path")" = "packages/web/pnpm-lock.yaml" || fail "default-branch evidence paths were not attached"
  ok "default branch run attaches complete inventory collection"
}

test_pull_request_run_attaches_exact_head_context() {
  reset_tmp
  write_fake_cli

  cat >"$TMP_ROOT/bin/git" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

if [[ "$*" == *"cat-file commit"* ]]; then
  printf '%s\n' \
    'tree aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' \
    'parent bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb' \
    'parent cccccccccccccccccccccccccccccccccccccccc' \
    'author StackRadar Tests <tests@stackradar.com> 1700000000 +0000' \
    'committer StackRadar Tests <tests@stackradar.com> 1700000000 +0000' \
    '' \
    'Merge pull request #42'
  exit 0
fi

printf 'M\0package-lock.json\0R100\0package-old.json\0package.json\0'
SH
  chmod +x "$TMP_ROOT/bin/git"

  cat >"$TMP_ROOT/bin/unzip" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"files":[{"path":"package-lock.json"},{"path":"package.json"}]}'
SH
  chmod +x "$TMP_ROOT/bin/unzip"

  cat >"$TMP_ROOT/event.json" <<'JSON'
{
  "repository": {"default_branch": "main"},
  "pull_request": {
    "number": 42,
    "html_url": "https://github.com/acme/radar/pull/42",
    "head": {"sha": "cccccccccccccccccccccccccccccccccccccccc", "ref": "deps", "repo": {"id": 20002}},
    "base": {"sha": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "ref": "main"}
  }
}
JSON

  local merge_sha expected_object_base64
  merge_sha="$("$TMP_ROOT/bin/git" --git-dir="$TMP_ROOT/repository.git" cat-file commit ignored | git hash-object -t commit --stdin)"
  expected_object_base64="$("$TMP_ROOT/bin/git" --git-dir="$TMP_ROOT/repository.git" cat-file commit ignored | base64 | tr -d '\r\n')"

  PATH="$TMP_ROOT/bin:$PATH" \
    FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_BUNDLE_EMPTY="1" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_GIT_DIR="$TMP_ROOT/repository.git" \
    STACKRADAR_SCAN_SCOPE="." \
    STACKRADAR_OIDC_TOKEN="oidc-token" \
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    GITHUB_SHA="$merge_sha" \
    INPUT_MODE="bundle-and-upload" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  grep -Fq -- "bundle --path $TMP_ROOT/work --output $TMP_ROOT/work/stackradar.zip" "$TMP_ROOT/cli.log" || fail "PR bundle was not attempted with released CLI arguments"
  grep -Fq -- "bundle --path $TMP_ROOT/work --output $TMP_ROOT/work/stackradar.zip --allow-empty" "$TMP_ROOT/cli.log" || fail "PR bundle did not retry for deletion-only evidence"
  context_path="$(awk '{for (i = 1; i <= NF; i++) if ($i == "--context-file") { print $(i + 1); exit }}' "$TMP_ROOT/cli.log")"
  test -f "$context_path" || fail "PR upload context file was not created"
  test "$(jq -r '.purpose' "$context_path")" = "pull_request" || fail "PR upload purpose was not set"
  test "$(jq -r '.pull_request.head_sha' "$context_path")" = "$merge_sha" || fail "PR merge SHA was not bound"
  test "$(jq -r '.pull_request.merge_commit.object_base64' "$context_path")" = "$expected_object_base64" || fail "PR merge commit proof did not match GITHUB_SHA"
  test "$(jq -r '.pull_request.changes | length' "$context_path")" = "0" || fail "untrusted changed paths were attached"
  test "$(jq -r '.pull_request.collection.expected_paths | length' "$context_path")" = "2" || fail "evidence coverage was not recorded"
  test "$(jq -r '.pull_request.collection.scope' "$context_path")" = "." || fail "repository scan scope was not recorded"
  test "$(jq -r '.collection.expected_paths | length' "$context_path")" = "2" || fail "top-level collection contract was not attached"
  ok "pull request run attaches attested merge and collection context"
}

test_real_cli_preserves_scoped_repository_contract() {
  reset_tmp
  create_fixture_repository
  local cli_path="${STACKRADAR_REAL_CLI_PATH:?STACKRADAR_REAL_CLI_PATH is required for the cross-repository contract test}"

  cat >"$TMP_ROOT/event.json" <<JSON
{
  "repository": {"id": 20002, "full_name": "acme/radar", "default_branch": "main"},
  "pull_request": {
    "number": 42,
    "head": {"sha": "$FIXTURE_HEAD_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}},
    "base": {"sha": "$FIXTURE_BASE_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}}
  }
}
JSON

  GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$FIXTURE_MERGE_SHA" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="packages/web" \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout"

  local prepared_path repository_root git_dir scope bundle_path
  prepared_path="$(sed -n 's/^path=//p' "$TMP_ROOT/out/github-output")"
  repository_root="$(sed -n 's/^repository-root=//p' "$TMP_ROOT/out/github-output")"
  git_dir="$(sed -n 's/^git-dir=//p' "$TMP_ROOT/out/github-output")"
  scope="$(sed -n 's/^scope=//p' "$TMP_ROOT/out/github-output")"
  bundle_path="$TMP_ROOT/work/scoped.zip"

  STACKRADAR_CLI_PATH="$cli_path" \
    STACKRADAR_GIT_DIR="$git_dir" \
    STACKRADAR_REPOSITORY_ROOT="$repository_root" \
    STACKRADAR_SCAN_SCOPE="$scope" \
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    INPUT_MODE="bundle" \
    INPUT_PATH="$prepared_path" \
    INPUT_BUNDLE_PATH="$bundle_path" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  test "$(unzip -p "$bundle_path" stackradar-manifest.json | jq -r '.git.commit_sha')" = "$FIXTURE_MERGE_SHA" ||
    fail "real CLI bundle did not carry the prepared merge commit"
  test "$(unzip -p "$bundle_path" stackradar-manifest.json | jq -r '.files[0].path')" = "packages/web/pnpm-lock.yaml" ||
    fail "real CLI bundle did not use a repository-relative scoped path"
  unzip -Z1 "$bundle_path" | grep -Fxq "packages/web/pnpm-lock.yaml" ||
    fail "real CLI zip entry did not use the canonical repository path"

  ok "real CLI and action preserve the scoped repository contract"
}

test_real_cli_bundles_deletion_only_pull_request() {
  reset_tmp
  create_deletion_only_fixture_repository
  local cli_path="${STACKRADAR_REAL_CLI_PATH:?STACKRADAR_REAL_CLI_PATH is required for the cross-repository contract test}"

  cat >"$TMP_ROOT/event.json" <<JSON
{
  "repository": {"id": 20002, "full_name": "acme/radar", "default_branch": "main"},
  "pull_request": {
    "number": 42,
    "head": {"sha": "$FIXTURE_HEAD_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}},
    "base": {"sha": "$FIXTURE_BASE_SHA", "repo": {"id": 20002, "full_name": "acme/radar"}}
  }
}
JSON

  GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    GITHUB_REPOSITORY="acme/radar" \
    GITHUB_SHA="$FIXTURE_MERGE_SHA" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_PATH="." \
    run_with_outputs "$ROOT/src/prepare-repository.sh" \
      --repository-url "$FIXTURE_ORIGIN" \
      --skip-auth-for-test \
      >"$TMP_ROOT/stdout"

  local prepared_path repository_root git_dir bundle_path
  prepared_path="$(sed -n 's/^path=//p' "$TMP_ROOT/out/github-output")"
  repository_root="$(sed -n 's/^repository-root=//p' "$TMP_ROOT/out/github-output")"
  git_dir="$(sed -n 's/^git-dir=//p' "$TMP_ROOT/out/github-output")"
  bundle_path="$TMP_ROOT/work/deletion-only.zip"

  STACKRADAR_CLI_PATH="$cli_path" \
    STACKRADAR_GIT_DIR="$git_dir" \
    STACKRADAR_REPOSITORY_ROOT="$repository_root" \
    STACKRADAR_SCAN_SCOPE="." \
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    INPUT_MODE="bundle" \
    INPUT_PATH="$prepared_path" \
    INPUT_BUNDLE_PATH="$bundle_path" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  test "$(unzip -p "$bundle_path" stackradar-manifest.json | jq -r '.git.commit_sha')" = "$FIXTURE_MERGE_SHA" ||
    fail "deletion-only bundle did not carry the PR merge commit"
  test "$(unzip -p "$bundle_path" stackradar-manifest.json | jq -r '.files | length')" = "0" ||
    fail "deletion-only bundle should contain no dependency files"

  ok "real CLI and action bundle deletion-only pull requests"
}

test_run_dry_run_calls_cli_upload_dry_run_without_token() {
  reset_tmp
  write_fake_cli
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    INPUT_MODE="bundle-and-upload" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="true" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  grep -Fq "upload $TMP_ROOT/work/stackradar.zip --api-url https://stackradar.com --dry-run" "$TMP_ROOT/cli.log" || fail "dry-run did not call CLI upload --dry-run"
  if grep -Fq -- "--token" "$TMP_ROOT/cli.log"; then
    fail "dry-run should not pass a token"
  fi
  assert_output_contains "status=dry-run"
  ok "dry-run delegates to CLI upload --dry-run without token"
}

test_run_dry_run_writes_no_url() {
  reset_tmp
  write_fake_cli
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_DRY_RUN_URL="https://stackradar.com/organizations/acme/projects/web" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    INPUT_MODE="bundle-and-upload" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="true" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  assert_no_url_output
  assert_summary_empty
  assert_output_contains "status=dry-run"
  ok "dry-run writes no url output or summary"
}

test_run_passes_integration_with_action_ref() {
  reset_tmp
  write_fake_cli
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_INTEGRATION_LOG="$TMP_ROOT/integration.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_ACTION_REF="v1" \
    INPUT_MODE="bundle-and-upload" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="static-token" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  test "$(cat "$TMP_ROOT/integration.log")" = $'bundle stackradar-action@v1\nupload stackradar-action@v1' || {
    cat "$TMP_ROOT/integration.log" >&2
    fail "STACKRADAR_INTEGRATION did not carry the action ref"
  }
  if grep -Fq -- "--integration" "$TMP_ROOT/cli.log"; then
    fail "integration should not be passed as a CLI argument"
  fi
  ok "bundle and upload receive STACKRADAR_INTEGRATION with the action ref"
}

test_run_passes_integration_without_action_ref() {
  reset_tmp
  write_fake_cli
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_INTEGRATION_LOG="$TMP_ROOT/integration.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_ACTION_REF="" \
    STACKRADAR_INTEGRATION="caller-value" \
    INPUT_MODE="bundle-and-upload" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="true" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout"

  test "$(cat "$TMP_ROOT/integration.log")" = $'bundle stackradar-action\nupload stackradar-action' || {
    cat "$TMP_ROOT/integration.log" >&2
    fail "STACKRADAR_INTEGRATION was not the bare action name without a ref"
  }
  ok "bundle and upload receive STACKRADAR_INTEGRATION without an action ref"
}

test_fail_on_error_false_suppresses_upload_failure() {
  reset_tmp
  write_fake_cli
  printf "bundle-bytes" >"$TMP_ROOT/work/stackradar.zip"

  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_UPLOAD_FAIL="1" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_OIDC_TOKEN="oidc-token" \
    INPUT_MODE="upload" \
    INPUT_PATH="." \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="false" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"

  grep -Fq "::warning::StackRadar upload failed." "$TMP_ROOT/stderr" || fail "upload failure was not downgraded to a warning"
  assert_output_contains "status=upload-failed"
  ok "fail-on-error false suppresses upload failure"
}

test_fail_on_error_false_suppresses_bundle_failure() {
  reset_tmp
  write_fake_cli

  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_BUNDLE_FAIL="1" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    INPUT_MODE="bundle-and-upload" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="false" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"

  grep -Fq "::warning::StackRadar bundle failed." "$TMP_ROOT/stderr" || fail "bundle failure was not downgraded to a warning"
  assert_output_contains "status=bundle-failed"
  if grep -Fq "upload" "$TMP_ROOT/cli.log"; then
    fail "bundle failure should not continue to upload"
  fi
  ok "fail-on-error false suppresses bundle failure"
}

test_fail_on_error_false_suppresses_pull_request_context_failure() {
  reset_tmp
  write_fake_cli
  printf "bundle-bytes" >"$TMP_ROOT/work/stackradar.zip"

  cat >"$TMP_ROOT/bin/git" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
exit 0
SH
  chmod +x "$TMP_ROOT/bin/git"

  cat >"$TMP_ROOT/bin/unzip" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
exit 9
SH
  chmod +x "$TMP_ROOT/bin/unzip"

  cat >"$TMP_ROOT/event.json" <<'JSON'
{
  "repository": {"default_branch": "main"},
  "pull_request": {
    "number": 42,
    "html_url": "https://github.com/acme/radar/pull/42",
    "head": {"sha": "cccccccccccccccccccccccccccccccccccccccc", "ref": "deps", "repo": {"id": 20002}},
    "base": {"sha": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "ref": "main"}
  }
}
JSON

  PATH="$TMP_ROOT/bin:$PATH" \
    FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_OIDC_TOKEN="oidc-token" \
    GITHUB_EVENT_NAME="pull_request" \
    GITHUB_EVENT_PATH="$TMP_ROOT/event.json" \
    INPUT_MODE="upload" \
    INPUT_PATH="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="false" \
    INPUT_TOKEN="" \
    INPUT_EXCLUDE="" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"

  grep -Fq "::warning::StackRadar could not collect upload context." "$TMP_ROOT/stderr" || fail "context failure was not downgraded to a warning"
  assert_output_contains "status=context-failed"
  if [ -f "$TMP_ROOT/cli.log" ] && grep -Fq "upload" "$TMP_ROOT/cli.log"; then
    fail "context failure should not continue to upload"
  fi
  ok "fail-on-error false suppresses pull request context failure"
}

test_default_branch_run_stops_when_the_manifest_cannot_be_read() {
  reset_tmp
  write_fake_cli
  printf "bundle-bytes" >"$TMP_ROOT/work/stackradar.zip"

  # Valid output followed by a failure: the exit code must count, not the output.
  cat >"$TMP_ROOT/bin/unzip" <<'SH'
#!/usr/bin/env bash
printf '%s\n' '{"files":[]}'
exit 9
SH
  chmod +x "$TMP_ROOT/bin/unzip"

  if PATH="$TMP_ROOT/bin:$PATH" \
    FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    STACKRADAR_REPOSITORY_ROOT="$TMP_ROOT/work" \
    STACKRADAR_OIDC_TOKEN="oidc-token" \
    GITHUB_EVENT_NAME="push" \
    INPUT_MODE="upload" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="$TMP_ROOT/work/stackradar.zip" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    run_with_outputs "$ROOT/src/run-stackradar.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "an unreadable bundle manifest should fail the upload"
  fi

  grep -Fq "::error::StackRadar could not collect upload context." "$TMP_ROOT/stderr" || fail "context failure was not reported"
  if [ -f "$TMP_ROOT/cli.log" ] && grep -Fq "upload" "$TMP_ROOT/cli.log"; then
    fail "context failure should not continue to upload"
  fi
  ok "default branch run stops when the bundle manifest cannot be read"
}

test_install_maps_platform_and_outputs_cli_version() {
  reset_tmp
  local archive_name="stackradar_1.2.3_linux_amd64.tar.gz"
  local release_dir="$TMP_ROOT/release"
  mkdir -p "$release_dir/archive/bin"
  write_fake_cli
  cp "$TMP_ROOT/bin/stackradar" "$release_dir/archive/stackradar"
  tar -C "$release_dir/archive" -czf "$release_dir/$archive_name" stackradar
  local checksum
  checksum="$(shasum -a 256 "$release_dir/$archive_name" | awk '{print $1}')"
  printf '%s  %s\n' "$checksum" "$archive_name" >"$release_dir/stackradar_1.2.3_checksums.txt"
  printf '{}' >"$release_dir/stackradar_1.2.3_checksums.txt.sigstore.json"

cat >"$TMP_ROOT/bin/curl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
out=""
url=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o|--output)
      shift
      out="${1:?missing output value}"
      ;;
    -o*)
      out="${1#-o}"
      ;;
    --url)
      shift
      url="${1:?missing url value}"
      ;;
    -H|--header|-X|--request|-w|--write-out|--connect-timeout|--data|--data-binary|--data-raw|--max-time|--proto|--retry|--retry-delay|--retry-max-time)
      shift
      ;;
    --fail|--head|--location|--show-error|--silent|--tlsv1.2)
      ;;
    -*)
      ;;
    *)
      url="$1"
      ;;
  esac
  shift || true
done
test -n "$out" || { echo "missing curl output" >&2; exit 2; }
test -n "$url" || { echo "missing curl url" >&2; exit 2; }
name="${url##*/}"
cp "${FAKE_RELEASE_DIR:?}/$name" "$out"
SH
  chmod +x "$TMP_ROOT/bin/curl"

  PATH="$TMP_ROOT/bin:$PATH" \
    RUNNER_OS="Linux" \
    RUNNER_ARCH="X64" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_CLI_VERSION="v1.2.3" \
    INPUT_VERIFY="checksum" \
    FAKE_RELEASE_DIR="$release_dir" \
    FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    run_with_outputs "$ROOT/src/install-cli.sh" \
      --release-base-url "https://example.test/releases" \
      --skip-cosign-verify-for-test \
      >"$TMP_ROOT/stdout"

  assert_output_contains "cli-version=1.2.3"
  assert_output_matches "^cli-path=$TMP_ROOT/runner/stackradar-action[.][^/]+/bin/stackradar$"
  ok "install maps platform, verifies checksum, and outputs CLI path"
}

test_install_rejects_ambient_trust_overrides() {
  reset_tmp

  if STACKRADAR_CLI_REPOSITORY="attacker/fork" \
    STACKRADAR_RELEASE_BASE_URL="https://example.test/releases" \
    STACKRADAR_SKIP_COSIGN_VERIFY="true" \
    RUNNER_OS="Linux" \
    RUNNER_ARCH="X64" \
    RUNNER_TEMP="$TMP_ROOT/runner" \
    INPUT_CLI_VERSION="v1.2.3" \
    INPUT_VERIFY="checksum" \
    "$ROOT/src/install-cli.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "install should reject hidden ambient trust overrides"
  fi

  grep -Fq "Unsupported environment override" "$TMP_ROOT/stderr" || {
    echo "stderr:" >&2
    cat "$TMP_ROOT/stderr" >&2
    fail "hidden override rejection message was unclear"
  }

  ok "install rejects ambient trust overrides"
}

run_fake_sbom() {
  FAKE_CLI_LOG="$TMP_ROOT/cli.log" \
    FAKE_SBOM_ARGS_LOG="$TMP_ROOT/sbom-args.log" \
    FAKE_SBOM_CWD_LOG="$TMP_ROOT/sbom-cwd.log" \
    FAKE_TOKEN_LOG="$TMP_ROOT/token.log" \
    STACKRADAR_CLI_PATH="$TMP_ROOT/bin/stackradar" \
    GITHUB_WORKSPACE="$TMP_ROOT/work" \
    INPUT_API_URL="https://stackradar.com" \
    run_with_outputs "$ROOT/src/upload-sbom.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"
}

assert_sbom_args() {
  local expected="$1"
  test "$(cat "$TMP_ROOT/sbom-args.log")" = "$expected" || {
    echo "sbom upload arguments:" >&2
    cat "$TMP_ROOT/sbom-args.log" >&2
    fail "sbom upload was not called with the expected arguments"
  }
}

test_validate_rejects_sbom_with_bundle_mode() {
  reset_tmp
  if INPUT_MODE="bundle" \
    INPUT_VERIFY="strict" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_SBOM="dist/sbom.spdx.json" \
    "$ROOT/src/validate-inputs.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "validate-inputs should reject sbom with mode: bundle"
  fi
  grep -Fq "sbom cannot be used with mode: bundle" "$TMP_ROOT/stderr" || fail "sbom with bundle mode error was unclear"

  INPUT_MODE="upload" \
    INPUT_VERIFY="strict" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_BUNDLE_PATH="stackradar.zip" \
    INPUT_SBOM="dist/sbom.spdx.json" \
    "$ROOT/src/validate-inputs.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr" ||
    fail "validate-inputs should accept sbom with mode: upload"
  ok "validate-inputs rejects sbom with mode: bundle"
}

test_validate_rejects_blank_sbom() {
  reset_tmp
  if INPUT_MODE="bundle-and-upload" \
    INPUT_VERIFY="strict" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_SBOM=$'  \n\n' \
    "$ROOT/src/validate-inputs.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "validate-inputs should reject an sbom input with no paths"
  fi
  grep -Fq "sbom must name at least one file, folder or glob" "$TMP_ROOT/stderr" || fail "blank sbom error was unclear"
  ok "validate-inputs rejects an sbom input with no paths"
}

validate_sbom() {
  local event="$1" ref="$2" default_branch="$3" dry_run="$4" sbom="$5"
  GITHUB_EVENT_NAME="$event" \
    GITHUB_REF="$ref" \
    STACKRADAR_DEFAULT_BRANCH="$default_branch" \
    INPUT_MODE="bundle-and-upload" \
    INPUT_VERIFY="strict" \
    INPUT_DRY_RUN="$dry_run" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_SBOM="$sbom" \
    run_with_outputs "$ROOT/src/validate-inputs.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"
}

assert_sbom_skipped() {
  local event="$1" ref="$2" default_branch="$3" notice="$4"
  validate_sbom "$event" "$ref" "$default_branch" "false" "dist/sbom.spdx.json"
  test "$(cat "$TMP_ROOT/stdout")" = "::notice::$notice" ||
    fail "validate-inputs did not explain the skipped SBOM upload on $event $ref"
  test "$(cat "$TMP_ROOT/out/github-output")" = "sbom-skip=true" ||
    fail "validate-inputs did not skip the SBOM upload on $event $ref"
}

assert_sbom_not_skipped() {
  validate_sbom "$@"
  if grep -Fq "::notice::" "$TMP_ROOT/stdout" || [ -s "$TMP_ROOT/out/github-output" ]; then
    fail "validate-inputs should not skip the SBOM upload with: $*"
  fi
}

test_validate_skips_sbom_on_pull_request_and_merge_queue_events() {
  reset_tmp
  local event ref notice
  for event in pull_request pull_request_target merge_group; do
    notice="SBOM upload is skipped on pull request events."
    ref="refs/pull/7/merge"
    case "$event" in
      pull_request_target)
        ref="refs/heads/main"
        ;;
      merge_group)
        notice="SBOM upload is skipped on merge queue runs."
        ref="refs/heads/gh-readonly-queue/main/pr-7-0123456789abcdef"
        ;;
    esac

    assert_sbom_skipped "$event" "$ref" "main" "$notice"
    assert_sbom_skipped "$event" "" "" "$notice"
    assert_sbom_not_skipped "$event" "$ref" "main" "false" ""
    assert_sbom_not_skipped "$event" "$ref" "main" "true" "dist/sbom.spdx.json"
  done
  ok "validate-inputs skips the SBOM upload on pull request and merge queue events unless dry-run"
}

test_validate_skips_sbom_on_other_branches() {
  reset_tmp
  local rule="only the default branch (main) and tags upload SBOMs."
  assert_sbom_skipped push "refs/heads/feature/try/x" "main" "SBOM upload is skipped on branch feature/try/x: $rule"
  assert_sbom_skipped workflow_dispatch "refs/heads/feature/x" "main" "SBOM upload is skipped on branch feature/x: $rule"
  assert_sbom_skipped push "refs/heads/Main" "main" "SBOM upload is skipped on branch Main: $rule"
  assert_sbom_skipped push "refs/heads/50%0A::error::x" "main" "SBOM upload is skipped on branch 50%250A::error::x: $rule"
  assert_sbom_skipped push "refs/heads/main" "release/2.x" \
    "SBOM upload is skipped on branch main: only the default branch (release/2.x) and tags upload SBOMs."

  assert_sbom_not_skipped push "refs/heads/feature/x" "main" "true" "dist/sbom.spdx.json"
  assert_sbom_not_skipped push "refs/heads/feature/x" "main" "false" ""
  ok "validate-inputs skips the SBOM upload on branches other than the default branch unless dry-run"
}

test_validate_uploads_sbom_on_default_branch_tags_and_unknown_refs() {
  reset_tmp
  local sbom="dist/sbom.spdx.json"
  assert_sbom_not_skipped push "refs/heads/main" "main" "false" "$sbom"
  assert_sbom_not_skipped schedule "refs/heads/release/2.x" "release/2.x" "false" "$sbom"
  assert_sbom_not_skipped push "refs/tags/v1.2.3" "main" "false" "$sbom"
  assert_sbom_not_skipped release "refs/tags/v1.2.3" "main" "false" "$sbom"
  assert_sbom_not_skipped push "refs/heads/feature/x" "" "false" "$sbom"
  assert_sbom_not_skipped push "" "main" "false" "$sbom"
  assert_sbom_not_skipped push "refs/notes/x" "main" "false" "$sbom"
  ok "validate-inputs leaves the SBOM upload on for the default branch, tags and unknown refs"
}

test_action_reads_the_sbom_skip_in_every_step() {
  local skip="steps.validate.outputs.sbom-skip != 'true'"
  local step condition
  for step in cosign slsa-verifier install sbom-oidc sbom; do
    condition="$(awk -v id="      id: $step" '$0 == id { found = 1; next } found && /^      shell:|^      uses:/ { exit } found' "$ROOT/action.yml")"
    [[ "$condition" == *"$skip"* ]] || fail "the $step step does not read the SBOM skip"
  done
  if grep -Fq "github.event_name" "$ROOT/action.yml"; then
    fail "action.yml should leave the event check to validate-inputs"
  fi
  # shellcheck disable=SC2016
  grep -Fq 'STACKRADAR_DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}' "$ROOT/action.yml" ||
    fail "action.yml does not pass the default branch to validate-inputs"
  ok "every SBOM step reads the skip from validate-inputs"
}

test_sbom_upload_passes_one_path() {
  reset_tmp
  write_fake_cli
  STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/sbom.spdx.json" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom

  assert_sbom_args $'--api-url\nhttps://stackradar.com\n--\ndist/sbom.spdx.json'
  test "$(cat "$TMP_ROOT/sbom-cwd.log")" = "$(cd "$TMP_ROOT/work" && pwd)" ||
    fail "sbom upload did not run from the caller workspace"
  assert_output_contains "sbom-upload-id=sbom-789"
  assert_output_contains "sbom-status=uploaded"
  ok "sbom upload passes one path from the workspace"
}

test_sbom_upload_passes_each_line_as_one_argument() {
  reset_tmp
  write_fake_cli
  # A matching file must stay unexpanded: the CLI expands globs itself.
  mkdir -p "$TMP_ROOT/work/dist"
  printf '{}' >"$TMP_ROOT/work/dist/a.spdx.json"
  STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM=$'dist/*.spdx.json\n\n  build output/sbom.cdx.json  \r\nreports/sbom/\n--help\n' \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom

  assert_sbom_args $'--api-url\nhttps://stackradar.com\n--\ndist/*.spdx.json\nbuild output/sbom.cdx.json\nreports/sbom/\n--help'
  ok "sbom upload passes each line as one unexpanded path argument"
}

test_sbom_upload_passes_stream_only_when_set() {
  reset_tmp
  write_fake_cli
  STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_SBOM_STREAM="web-arm64" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom

  assert_sbom_args $'--api-url\nhttps://stackradar.com\n--stream\nweb-arm64\n--\ndist/'

  STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_SBOM_STREAM="" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom

  if grep -Fxq -- "--stream" "$TMP_ROOT/sbom-args.log"; then
    fail "sbom upload should leave the stream to the CLI when sbom-stream is empty"
  fi
  ok "sbom upload passes --stream only when sbom-stream is set"
}

test_sbom_upload_uses_its_own_token_and_masks_it() {
  reset_tmp
  write_fake_cli
  FAKE_SBOM_ENV_LOG="$TMP_ROOT/sbom-env.log" \
    STACKRADAR_INGEST_KEY="caller-ingest-key" \
    STACKRADAR_OIDC_TOKEN="bundle-oidc-token" \
    STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom

  grep -Fq "::add-mask::sbom-oidc-token" "$TMP_ROOT/stdout" || fail "SBOM OIDC token was not masked"
  grep -Fxq "sbom-oidc-token" "$TMP_ROOT/token.log" || fail "SBOM OIDC token was not passed through STACKRADAR_TOKEN"
  grep -Fxq "ingest_key=<unset>" "$TMP_ROOT/sbom-env.log" || fail "a caller Ingest Key reached the CLI"
  if grep -Fq "token" "$TMP_ROOT/sbom-args.log"; then
    fail "SBOM token should not be passed as a CLI argument"
  fi

  STACKRADAR_SBOM_OIDC_TOKEN="" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="static-token" \
    run_fake_sbom

  grep -Fq "::add-mask::static-token" "$TMP_ROOT/stdout" || fail "input token was not masked for the SBOM upload"
  grep -Fxq "static-token" "$TMP_ROOT/token.log" || fail "input token was not used for the SBOM upload"
  ok "sbom upload uses its own OIDC token, or the token input, and masks it"
}

test_sbom_upload_without_token_fails() {
  reset_tmp
  write_fake_cli
  if STACKRADAR_SBOM_OIDC_TOKEN="" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom; then
    fail "sbom upload without a token should fail"
  fi
  grep -Fq "::error::Unable to upload SBOMs without a token" "$TMP_ROOT/stderr" || fail "missing SBOM token error was unclear"
  test ! -e "$TMP_ROOT/sbom-args.log" || fail "sbom upload should not run without a token"
  ok "sbom upload fails without a token"
}

test_sbom_upload_dry_run_without_token() {
  reset_tmp
  write_fake_cli
  STACKRADAR_TOKEN="caller-token" \
    STACKRADAR_SBOM_OIDC_TOKEN="" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="true" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom

  assert_sbom_args $'--api-url\nhttps://stackradar.com\n--dry-run\n--\ndist/'
  test "$(cat "$TMP_ROOT/token.log")" = "" || fail "SBOM dry run should pass no token"
  grep -Fq "SBOM upload dry run:" "$TMP_ROOT/stdout" || fail "SBOM dry-run report was not printed"
  if grep -q '^sbom-upload-id=' "$TMP_ROOT/out/github-output"; then
    fail "SBOM dry run should not set sbom-upload-id"
  fi
  assert_output_contains "sbom-status=dry-run"
  ok "sbom dry run calls sbom upload --dry-run without a token"
}

test_sbom_upload_failure_fails_or_warns() {
  reset_tmp
  write_fake_cli
  if FAKE_SBOM_FAIL="1" \
    STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom; then
    fail "a failed SBOM upload should fail when fail-on-error is true"
  fi
  grep -Fq "::error::StackRadar SBOM upload failed." "$TMP_ROOT/stderr" || fail "SBOM upload failure was not an error"
  grep -Fq "invalid SBOM" "$TMP_ROOT/stderr" || fail "CLI output for the failed SBOM upload was hidden"

  FAKE_SBOM_FAIL="1" \
    STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="false" \
    INPUT_TOKEN="" \
    run_fake_sbom ||
    fail "fail-on-error false should suppress a failed SBOM upload"
  grep -Fq "::warning::StackRadar SBOM upload failed." "$TMP_ROOT/stderr" || fail "SBOM upload failure was not downgraded to a warning"
  if grep -q '^sbom-upload-id=' "$TMP_ROOT/out/github-output"; then
    fail "a failed SBOM upload should not set sbom-upload-id"
  fi
  assert_output_contains "sbom-status=failed"
  ok "a failed SBOM upload fails, or warns with fail-on-error false"
}

test_sbom_upload_explains_cli_without_sbom_command() {
  reset_tmp
  write_fake_cli
  if FAKE_SBOM_UNSUPPORTED="1" \
    STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom; then
    fail "an SBOM upload with a CLI that has no sbom command should fail"
  fi
  grep -Fq "::error::SBOM upload needs a StackRadar CLI release that includes stackradar sbom upload." "$TMP_ROOT/stderr" ||
    fail "the old CLI error did not name the missing command"
  if grep -Fq "unknown command" "$TMP_ROOT/stderr"; then
    fail "the old CLI error should not be only the CLI's unknown command message"
  fi

  FAKE_SBOM_UNSUPPORTED="1" \
    STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="false" \
    INPUT_TOKEN="" \
    run_fake_sbom ||
    fail "fail-on-error false should suppress the old CLI error"
  grep -Fq "::warning::SBOM upload needs a StackRadar CLI release" "$TMP_ROOT/stderr" || fail "the old CLI error was not downgraded to a warning"
  assert_output_contains "sbom-status=failed"
  ok "sbom upload explains a CLI release without the sbom command"
}

test_sbom_upload_passes_integration() {
  reset_tmp
  write_fake_cli
  FAKE_INTEGRATION_LOG="$TMP_ROOT/integration.log" \
    STACKRADAR_ACTION_REF="v1" \
    STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_fake_sbom

  test "$(cat "$TMP_ROOT/integration.log")" = $'sbom stackradar-action@v1\nsbom stackradar-action@v1' || {
    cat "$TMP_ROOT/integration.log" >&2
    fail "STACKRADAR_INTEGRATION did not reach the SBOM upload"
  }
  ok "sbom upload receives STACKRADAR_INTEGRATION"
}

test_sbom_upload_turns_off_workflow_commands_for_cli_output() {
  reset_tmp
  write_fake_cli
  FAKE_SBOM_FAIL="1" \
    STACKRADAR_SBOM_OIDC_TOKEN="sbom-oidc-token" \
    INPUT_SBOM="dist/" \
    INPUT_DRY_RUN="false" \
    INPUT_FAIL_ON_ERROR="false" \
    INPUT_TOKEN="" \
    run_fake_sbom

  local stop_token
  stop_token="$(sed -n 's/^::stop-commands::\(.*\)$/\1/p' "$TMP_ROOT/stderr")"
  test -n "$stop_token" || fail "CLI output was printed with workflow commands on"
  awk -v token="::$stop_token::" '
    /invalid SBOM/ { inside_seen = started && !ended }
    /^::stop-commands::/ { started = 1 }
    $0 == token { ended = 1 }
    END { exit !(inside_seen && ended) }
  ' "$TMP_ROOT/stderr" || fail "CLI output was not inside the stop-commands block"
  tail -n 1 "$TMP_ROOT/stderr" | grep -Fq "::warning::StackRadar SBOM upload failed." ||
    fail "the warning must come after workflow commands are turned back on"
  ok "sbom upload prints CLI output with workflow commands turned off"
}

test_request_oidc_honors_fail_on_error_for_sbom_token() {
  reset_tmp
  if ACTIONS_ID_TOKEN_REQUEST_URL="" \
    ACTIONS_ID_TOKEN_REQUEST_TOKEN="" \
    INPUT_OIDC_AUDIENCE="stackradar.com" \
    run_with_outputs "$ROOT/src/request-oidc-token.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr"; then
    fail "a missing OIDC permission should fail by default"
  fi
  grep -Fq "::error::Unable to request a GitHub Actions OIDC token." "$TMP_ROOT/stderr" || fail "missing OIDC permission error was unclear"

  ACTIONS_ID_TOKEN_REQUEST_URL="" \
    ACTIONS_ID_TOKEN_REQUEST_TOKEN="" \
    INPUT_OIDC_AUDIENCE="stackradar.com" \
    INPUT_FAIL_ON_ERROR="false" \
    run_with_outputs "$ROOT/src/request-oidc-token.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr" ||
    fail "fail-on-error false should turn a failed OIDC request into a warning"
  grep -Fq "::warning::Unable to request a GitHub Actions OIDC token." "$TMP_ROOT/stderr" || fail "failed OIDC request was not a warning"
  if grep -q '^token=' "$TMP_ROOT/out/github-output"; then
    fail "a failed OIDC request should not output a token"
  fi
  ok "request-oidc-token honors fail-on-error when it is passed"
}

test_real_cli_sbom_dry_run() {
  reset_tmp
  local cli_path="${STACKRADAR_REAL_CLI_PATH:?STACKRADAR_REAL_CLI_PATH is required for the cross-repository contract test}"

  STACKRADAR_CLI_PATH="$cli_path" \
    GITHUB_WORKSPACE="$ROOT" \
    GITHUB_REPOSITORY="acme/radar" \
    INPUT_SBOM=$'tests/fixtures/sbom/\n' \
    INPUT_API_URL="https://stackradar.com" \
    INPUT_DRY_RUN="true" \
    INPUT_FAIL_ON_ERROR="true" \
    INPUT_TOKEN="" \
    run_with_outputs "$ROOT/src/upload-sbom.sh" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr" || {
    cat "$TMP_ROOT/stdout" "$TMP_ROOT/stderr" >&2
    fail "real CLI sbom upload --dry-run failed"
  }

  grep -Fxq "SBOM upload dry run:" "$TMP_ROOT/stdout" || fail "real CLI did not print the SBOM dry-run report"
  grep -Fxq "  stream: radar" "$TMP_ROOT/stdout" || fail "real CLI did not default the stream to the repository name"
  grep -Fq "cyclonedx.json" "$TMP_ROOT/stdout" || fail "real CLI did not take the CycloneDX fixture from the folder"
  grep -Fxq "  file_count: 1" "$TMP_ROOT/stdout" || fail "real CLI did not count one SBOM file"
  grep -Fxq "  status: dry-run" "$TMP_ROOT/stdout" || fail "real CLI did not end the SBOM dry-run report"
  if grep -q '^sbom-upload-id=' "$TMP_ROOT/out/github-output"; then
    fail "real CLI SBOM dry run should not set sbom-upload-id"
  fi
  assert_output_contains "sbom-status=dry-run"
  ok "real CLI and action agree on the SBOM dry run"
}

test_validate_rejects_bad_mode
test_validate_rejects_sbom_with_bundle_mode
test_validate_rejects_blank_sbom
test_validate_skips_sbom_on_pull_request_and_merge_queue_events
test_validate_skips_sbom_on_other_branches
test_validate_uploads_sbom_on_default_branch_tags_and_unknown_refs
test_action_reads_the_sbom_skip_in_every_step
test_prepare_pull_request_uses_isolated_exact_head
test_prepare_push_uses_event_commit_without_workspace_checkout
test_prepare_repository_skips_fork_pull_requests
test_prepare_materializes_export_ignored_paths
test_prepare_does_not_fetch_pull_request_base
test_prepare_rerun_fetches_attested_sha_after_merge_ref_moves
test_prepare_fail_on_error_false_suppresses_fetch_failure
test_cleanup_rejects_unexpected_path
test_cleanup_rejects_traversal_out_of_runner_temp
test_request_oidc_masks_token
test_run_bundle_mode_does_not_upload
test_run_upload_mode_uses_oidc_token_and_masks_it
test_run_upload_mode_uses_input_token_without_cli_argument
test_run_upload_writes_url_output_and_summary_link
test_run_upload_without_url_line_writes_neither
test_run_upload_strips_carriage_return_from_url
test_run_upload_skips_summary_for_unsafe_url
test_run_upload_ignores_lines_that_only_contain_url
test_run_upload_ignores_url_line_not_after_status
test_run_upload_succeeds_when_summary_write_fails
test_zip_helpers_fall_back_to_windows_tar
test_default_branch_run_attaches_inventory_collection
test_pull_request_run_attaches_exact_head_context
test_real_cli_preserves_scoped_repository_contract
test_real_cli_bundles_deletion_only_pull_request
test_run_dry_run_calls_cli_upload_dry_run_without_token
test_run_dry_run_writes_no_url
test_run_passes_integration_with_action_ref
test_run_passes_integration_without_action_ref
test_fail_on_error_false_suppresses_upload_failure
test_fail_on_error_false_suppresses_bundle_failure
test_fail_on_error_false_suppresses_pull_request_context_failure
test_default_branch_run_stops_when_the_manifest_cannot_be_read
test_install_maps_platform_and_outputs_cli_version
test_install_rejects_ambient_trust_overrides
test_sbom_upload_passes_one_path
test_sbom_upload_passes_each_line_as_one_argument
test_sbom_upload_passes_stream_only_when_set
test_sbom_upload_uses_its_own_token_and_masks_it
test_sbom_upload_without_token_fails
test_sbom_upload_dry_run_without_token
test_sbom_upload_failure_fails_or_warns
test_sbom_upload_explains_cli_without_sbom_command
test_sbom_upload_passes_integration
test_sbom_upload_turns_off_workflow_commands_for_cli_output
test_request_oidc_honors_fail_on_error_for_sbom_token
test_real_cli_sbom_dry_run

echo "$pass_count tests passed"
