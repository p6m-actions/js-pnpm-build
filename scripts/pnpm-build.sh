#!/usr/bin/env bash
# The logic of p6m-actions/js-pnpm-build, one phase per invocation:
#
#   pnpm-build.sh node-options | lint | test | build | list
#
# action.yml runs each phase as its own step; lint, test, build and list run in `project-path`.
# Inputs arrive as INPUT_* environment variables, never interpolated into the script:
#
#   INPUT_NODE_OPTIONS                         node-options
#   INPUT_LINT_COMMAND,  INPUT_LINT_ARGS       lint-command,  lint-args
#   INPUT_TEST_COMMAND,  INPUT_TEST_ARGS       test-command,  test-args
#   INPUT_BUILD_COMMAND, INPUT_BUILD_ARGS      build-command, build-args
#
# A command and its arguments are a shell command line by design (`pnpm lint:strict --fix`,
# `FOO=1 pnpm test && pnpm e2e`), so they are evaluated as one, exactly as they were when the
# action interpolated them into its step. The specification is docs/design/build.md.
set -eo pipefail

phase="${1:-}"

# run_script LABEL KEY COMMAND ARGS SKIPPING FAILURE
# Runs COMMAND ARGS when package.json declares the script KEY; skips otherwise.
run_script() {
  local label="$1" key="$2" command="$3" args="$4" skipping="$5" failure="$6"
  echo "::group::Running $label"
  echo "Running command: $command $args"

  # Check if the $key script exists in package.json
  if grep -q "\"$key\":" package.json; then
    eval "$command $args" || {
      echo "::error::$failure Please check the logs above for errors."
      exit 1
    }
  else
    echo "No $key script found in package.json. Skipping $skipping."
  fi
  echo "::endgroup::"
}

case "$phase" in
  node-options)
    # Only this step's own environment: see the node-options claim in docs/design/build.md.
    export NODE_OPTIONS="${INPUT_NODE_OPTIONS-}"
    ;;

  lint)
    run_script "Lint" lint "${INPUT_LINT_COMMAND-pnpm lint}" "${INPUT_LINT_ARGS-}" \
      "linting" "Linting failed."
    ;;

  test)
    run_script "Tests" test "${INPUT_TEST_COMMAND-pnpm test}" "${INPUT_TEST_ARGS-}" \
      "tests" "Tests failed."
    ;;

  build)
    run_script "Build" build "${INPUT_BUILD_COMMAND-pnpm build}" "${INPUT_BUILD_ARGS-}" \
      "build" "Build failed."
    ;;

  list)
    # This is a simple placeholder to list applications
    # In real usage, you might need to adapt this to your project structure
    echo "::group::Built Applications"
    if command -v pnpm &> /dev/null && [ -f "package.json" ]; then
      echo "pnpm project with package.json found"
      if grep -q '"workspaces"' package.json; then
        echo "Workspace project detected"
        WORKSPACES=$(node -e "console.log(JSON.stringify(require('./package.json').workspaces || []))" | jq -r '.[]')
        echo "Workspaces: $WORKSPACES"
      fi
    fi
    echo "::endgroup::"
    ;;

  *)
    echo "usage: pnpm-build.sh node-options|lint|test|build|list" >&2
    exit 2
    ;;
esac
