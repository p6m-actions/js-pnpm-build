# Build

This document specifies what `js-pnpm-build` does with its inputs: when it runs the lint, test and
build commands, how it runs them, and what it reports. The logic is `scripts/pnpm-build.sh`, one
phase per bash step of `action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/build.prova.lua`. The proofs run the script in a scratch project with fake `pnpm` and `node`
binaries first on `PATH`; the fakes record every command they're given, and the environment it
carried.

One step is delegated and not proven here: `actions/upload-artifact` uploads the coverage reports.
Whether your lint, tests and build pass is your project's business; these proofs pin down what the
action asks for and how it reacts.

## The steps

<!-- claim: steps-wired -->
`action.yml` runs, in this order: the node-options phase; the lint phase when `run-lint` is
`true`; the test phase when `run-test` is `true`; the coverage upload when `archive-coverage` and
`run-test` are both `true`; the build phase when `run-build` is `true`; and the list phase when
`run-build` is `true` and every earlier step succeeded. The lint, test, build and list phases run in
`project-path`. Each bash step hands its inputs to the script through `INPUT_*` environment
variables and interpolates none into its `run` line.

## Running a command

The lint, test and build phases work the same way. Each has a command input (`lint-command`,
`test-command`, `build-command`), an arguments input (`lint-args`, `test-args`, `build-args`), and a
script name it looks for in `package.json` (`lint`, `test`, `build`).

<!-- claim: command-defaults -->
Without inputs, the commands are `pnpm lint`, `pnpm test` and `pnpm build`, with no arguments.

<!-- claim: command-is-shell -->
The command and its arguments, joined by a space, run as one shell command line. A command can use
quoting, `&&`, or an environment assignment, as it could when the action interpolated it into its
step.

<!-- claim: runs-when-declared -->
A phase runs its command only when `package.json` contains the text `"NAME":` for its script name,
such as `"lint":`. The check is on that fixed name, not on the command: a `lint-command` of
`pnpm lint:strict` still needs a `"lint":` entry.

<!-- claim: skipped-when-undeclared -->
When `package.json` has no such entry, or there is no `package.json`, the phase prints that it is
skipping, runs nothing, and succeeds.

<!-- claim: failure-fails-the-step -->
When the command fails, the phase prints a `::error::` annotation naming the phase and fails the
step with exit code 1, whatever code the command returned.

## Coverage

<!-- claim: coverage-archived -->
When `archive-coverage` and `run-test` are both `true`, the action uploads
`PROJECT/COVERAGE` as the artifact `test-coverage-report`, where `PROJECT` is `project-path` and
`COVERAGE` is `coverage-path` (default `coverage`).

## Listing what was built

<!-- claim: workspaces-listed -->
The list phase prints the `workspaces` of `package.json`, one per line, when `pnpm` is on `PATH`
and `package.json` mentions `"workspaces"`. It reads them with `node` and `jq`, and changes nothing.

## Node options

<!-- claim: node-options-stay-in-their-step -->
The node-options phase exports `node-options` as `NODE_OPTIONS` in a step of its own. The export
ends with that step, so the lint, test and build commands run without it, with whatever
`NODE_OPTIONS` the job already had.

This is a defect: the input is documented as applying to all processes, and doesn't. These proofs
hold the action to what it does today, so that the fix is a visible change to this claim.
