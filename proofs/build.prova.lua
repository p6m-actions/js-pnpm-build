-- Proofs for scripts/pnpm-build.sh and the steps in action.yml that run it.
--
-- Each proof runs one phase of the script in a scratch project with fake `pnpm` and `node` first
-- on PATH. Each fake appends one line per call to $FAKE_LOG: its name, the directory it ran in,
-- the NODE_OPTIONS it saw ("<unset>" when none), then its arguments, joined by the unit separator
-- (\31) so an argument with spaces stays one field. `pnpm` exits with $FAKE_PNPM_EXIT (default
-- 0). `node -e ...` prints package.json's workspaces as JSON, as the real expression would.
--
-- BUILD_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- broken one).

local SCRIPT = os.getenv("BUILD_SCRIPT") or (prova.root .. "/scripts/pnpm-build.sh")
local D = "docs/design/build.md#"

local function fake(name, body)
  return table.concat({
    "#!/usr/bin/env bash",
    "( IFS=$'\\037'; printf '%s\\n' \"" .. name .. "$IFS$PWD$IFS${NODE_OPTIONS-<unset>}$IFS$*\" ) >> \"$FAKE_LOG\"",
    body,
  }, "\n") .. "\n"
end

local FAKE_PNPM = fake("pnpm", 'exit "${FAKE_PNPM_EXIT:-0}"')
local FAKE_NODE = fake("node", [[if [ "$1" = "-e" ]; then jq -c '.workspaces // []' package.json; fi]])

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

local function joined(list, from)
  return table.concat(list, " ", from or 1)
end

local PHASES = {
  { phase = "lint", key = "lint", var = "LINT", group = "Running Lint", skip = "Skipping linting.",
    error = "::error::Linting failed. Please check the logs above for errors." },
  { phase = "test", key = "test", var = "TEST", group = "Running Tests", skip = "Skipping tests.",
    error = "::error::Tests failed. Please check the logs above for errors." },
  { phase = "build", key = "build", var = "BUILD", group = "Running Build", skip = "Skipping build.",
    error = "::error::Build failed. Please check the logs above for errors." },
}

-- A scratch project with the fakes on PATH.
-- opts.pnpm = false leaves pnpm off PATH.
local worlds = 0
local function world(t, opts)
  opts = opts or {}
  worlds = worlds + 1
  local root = t:tempdir("world" .. worlds)
  local w = { root = root, project = root .. "/project", bin = root .. "/bin", log = root .. "/calls.log" }
  fs.mkdir(w.project)
  fs.mkdir(w.bin)
  local fakes = { node = FAKE_NODE }
  if opts.pnpm ~= false then fakes.pnpm = FAKE_PNPM end
  for name, body in pairs(fakes) do
    fs.write(w.bin .. "/" .. name, body)
    shell.run({ "chmod", "+x", w.bin .. "/" .. name }, { check = true })
  end
  fs.write(w.log, "")

  function w.file(name, content) fs.write(w.project .. "/" .. name, content) end

  -- Run one phase. env: INPUT_* and FAKE_* overrides. PATH holds the fakes and the system tools
  -- the script needs, never a real pnpm or node.
  function w.run(phase, env)
    local github_env = root .. "/github_env"
    fs.write(github_env, "")
    local e = {
      PATH = w.bin .. ":/usr/bin:/bin",
      GITHUB_ENV = github_env,
      GITHUB_OUTPUT = root .. "/github_output",
      FAKE_LOG = w.log,
    }
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ "bash", SCRIPT, phase }, { cwd = w.project, env = e, merge_stderr = true, timeout = "30s" })
    return { code = r.code, log = r.stdout, env_file = fs.read(github_env) }
  end

  -- Every fake call so far: { name, dir, NODE_OPTIONS, args... }.
  function w.calls()
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do out[#out + 1] = split(l, "\31") end
    return out
  end

  return w
end

local function opts(covers)
  return { requires = { "bash", "jq" }, covers = covers }
end

local function each_phase(fn)
  for _, p in ipairs(PHASES) do fn(p) end
end

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml runs each step, in order, under its condition", opts({ D .. "steps-wired" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")

  local order = {}
  for step in action:gmatch("\n    %- name: ([^\n]+)") do order[#order + 1] = step end
  t:expect(table.concat(order, " | ")):equals(
    "Set Node Options | Lint | Test | Archive code coverage results | Build | List Built Applications")

  local phases = {}
  for phase in action:gmatch('scripts/pnpm%-build%.sh" ([%a%-]+)') do phases[#phases + 1] = phase end
  t:expect(joined(phases)):equals("node-options lint test build list")

  for run in action:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end

  local function block(name)
    local s = action:find("    %- name: " .. name:gsub("%p", "%%%0") .. "\n")
    local e = action:find("\n    %- name:", s + 1) or action:find("\n# Define the branding", s + 1)
    return action:sub(s, e)
  end
  t:expect(block("Set Node Options"), "node-options runs unconditionally"):never():contains("if:")
  t:expect(block("Set Node Options")):contains("INPUT_NODE_OPTIONS: ${{ inputs.node-options }}")
  t:expect(block("Lint")):contains("if: inputs.run-lint == 'true'")
  t:expect(block("Test")):contains("if: inputs.run-test == 'true'")
  t:expect(block("Archive code coverage results")):contains("if: inputs.archive-coverage == 'true' && inputs.run-test == 'true'")
  t:expect(block("Build")):contains("if: inputs.run-build == 'true'")
  t:expect(block("List Built Applications")):contains("if: inputs.run-build == 'true' && success()")
  for _, name in ipairs({ "Lint", "Test", "Build", "List Built Applications" }) do
    t:expect(block(name), name .. " runs in project-path"):contains("working-directory: ${{ inputs.project-path }}")
  end
  for _, p in ipairs({ { "Lint", "LINT", "lint" }, { "Test", "TEST", "test" }, { "Build", "BUILD", "build" } }) do
    local b = block(p[1])
    t:expect(b):contains("INPUT_" .. p[2] .. "_COMMAND: ${{ inputs." .. p[3] .. "-command }}")
    t:expect(b):contains("INPUT_" .. p[2] .. "_ARGS: ${{ inputs." .. p[3] .. "-args }}")
  end
end)

-- ── running a command ────────────────────────────────────────────────────────────────────────

prova.test("without inputs, each phase runs pnpm NAME", opts({ D .. "command-defaults" }), function(t)
  each_phase(function(p)
    local w = world(t)
    w.file("package.json", '{"scripts":{"' .. p.key .. '":"x"}}\n')
    local r = w.run(p.phase, {})
    t:expect(r.code, r.log):equals(0)
    local calls = w.calls()
    t:expect(#calls, p.phase):equals(1)
    t:expect(joined(calls[1], 4), p.phase):equals(p.key)
    t:expect(r.log):contains("Running command: pnpm " .. p.key)
  end)
  local action = fs.read(prova.root .. "/action.yml")
  for _, key in ipairs({ "lint", "test", "build" }) do
    t:expect(action):contains("  " .. key .. "-command:\n    description: \"Command to run for " ..
      (key == "lint" and "linting" or key == "test" and "testing" or "building") ..
      "\"\n    required: false\n    default: \"pnpm " .. key .. "\"")
    t:expect(action):contains("  " .. key .. "-args:\n    description: \"Additional arguments for the " ..
      key .. " command\"\n    required: false\n    default: \"\"")
  end
end)

prova.test("the command and its arguments run as one shell command line", opts({ D .. "command-is-shell" }), function(t)
  each_phase(function(p)
    local w = world(t)
    w.file("package.json", '{"scripts":{"' .. p.key .. '":"x"}}\n')
    local env = {}
    env["INPUT_" .. p.var .. "_COMMAND"] = 'NODE_OPTIONS=--trace-warnings pnpm run "' .. p.key .. ' all" && pnpm ' .. p.key
    env["INPUT_" .. p.var .. "_ARGS"] = "--filter 'my app'"
    local r = w.run(p.phase, env)
    t:expect(r.code, r.log):equals(0)
    local calls = w.calls()
    t:expect(#calls, p.phase .. ": " .. r.log):equals(2)
    t:expect(calls[1][3], "the assignment applies to its command"):equals("--trace-warnings")
    t:expect(calls[1][4] .. "|" .. calls[1][5]):equals("run|" .. p.key .. " all")
    t:expect(table.concat(calls[2], "|", 4)):equals(p.key .. "|--filter|my app")
  end)
end)

prova.test("a phase runs only when package.json names its script", opts({ D .. "runs-when-declared" }), function(t)
  each_phase(function(p)
    local w = world(t)
    -- The check is the fixed name: a custom command keyed under another name doesn't count.
    w.file("package.json", '{"scripts":{"' .. p.key .. ':strict":"x"}}\n')
    local env = {}
    env["INPUT_" .. p.var .. "_COMMAND"] = "pnpm " .. p.key .. ":strict"
    local r = w.run(p.phase, env)
    t:expect(r.code, r.log):equals(0)
    t:expect(#w.calls(), p.phase .. " ran without a \"" .. p.key .. "\": entry"):equals(0)

    w.file("package.json", '{"scripts":{"' .. p.key .. ':strict":"x", "' .. p.key .. '": "y"}}\n')
    r = w.run(p.phase, env)
    t:expect(r.code, r.log):equals(0)
    t:expect(joined(w.calls()[1], 4)):equals(p.key .. ":strict")
    t:expect(w.calls()[1][2]):contains("/project")
  end)
end)

prova.test("with no such script, or no package.json, the phase skips and succeeds", opts({ D .. "skipped-when-undeclared" }), function(t)
  each_phase(function(p)
    local w = world(t)
    local r = w.run(p.phase, {})
    t:expect(r.code, "no package.json: " .. r.log):equals(0)
    t:expect(r.log):contains("No " .. p.key .. " script found in package.json. " .. p.skip)
    w.file("package.json", '{"scripts":{"other":"x"}}\n')
    r = w.run(p.phase, {})
    t:expect(r.code, r.log):equals(0)
    t:expect(r.log):contains("No " .. p.key .. " script found in package.json. " .. p.skip)
    t:expect(r.log):contains("::group::" .. p.group)
    t:expect(r.log):contains("::endgroup::")
    t:expect(#w.calls(), p.phase .. " ran a command"):equals(0)
  end)
end)

prova.test("a failed command fails the step with code 1 and an annotation", opts({ D .. "failure-fails-the-step" }), function(t)
  each_phase(function(p)
    local w = world(t)
    w.file("package.json", '{"scripts":{"' .. p.key .. '":"x"}}\n')
    local r = w.run(p.phase, { FAKE_PNPM_EXIT = "7" })
    t:expect(r.code, p.phase):equals(1)
    t:expect(r.log):contains(p.error)
  end)
end)

-- ── coverage ─────────────────────────────────────────────────────────────────────────────────

prova.test("coverage uploads PROJECT/COVERAGE as test-coverage-report", opts({ D .. "coverage-archived" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")
  t:expect(action):contains(table.concat({
    "    - name: Archive code coverage results",
    "      if: inputs.archive-coverage == 'true' && inputs.run-test == 'true'",
    "      uses: actions/upload-artifact@v6",
    "      with:",
    "        name: test-coverage-report",
    "        path: ${{ inputs.project-path }}/${{ inputs.coverage-path }}",
  }, "\n"))
  t:expect(action):contains("  coverage-path:\n    description: \"Path to the coverage reports\"\n    required: false\n    default: \"coverage\"")
end)

-- ── listing ──────────────────────────────────────────────────────────────────────────────────

prova.test("the list phase prints the workspaces, one per line", opts({ D .. "workspaces-listed" }), function(t)
  local w = world(t)
  w.file("package.json", '{"workspaces":["apps/web","packages/ui"]}\n')
  local r = w.run("list", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("Workspace project detected\nWorkspaces: apps/web\npackages/ui\n")
  local calls = w.calls()
  t:expect(#calls):equals(1)
  t:expect(calls[1][1]):equals("node")
  t:expect(calls[1][5]):equals("console.log(JSON.stringify(require('./package.json').workspaces || []))")

  -- Without workspaces, or without pnpm, nothing is read.
  local plain = world(t)
  plain.file("package.json", '{"name":"app"}\n')
  r = plain.run("list", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("pnpm project with package.json found")
  t:expect(r.log):never():contains("Workspace")
  local nopnpm = world(t, { pnpm = false })
  nopnpm.file("package.json", '{"workspaces":["a"]}\n')
  r = nopnpm.run("list", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):never():contains("pnpm project")
  t:expect(#plain.calls() + #nopnpm.calls(), "node ran"):equals(0)
end)

-- ── node options ─────────────────────────────────────────────────────────────────────────────

prova.test("node-options is exported in its own step and reaches no command", opts({ D .. "node-options-stay-in-their-step" }), function(t)
  local w = world(t)
  w.file("package.json", '{"scripts":{"lint":"x"}}\n')
  local r = w.run("node-options", { INPUT_NODE_OPTIONS = "--max_old_space_size=4096" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.env_file, "node-options was handed to later steps"):equals("")
  t:expect(w.run("lint", {}).code):equals(0)
  t:expect(w.calls()[1][3]):equals("<unset>")

  local action = fs.read(prova.root .. "/action.yml")
  local count = 0
  for _ in action:gmatch("NODE_OPTIONS") do count = count + 1 end
  t:expect(count, "only the node-options step names NODE_OPTIONS"):equals(1)
end)
