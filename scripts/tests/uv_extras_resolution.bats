#!/usr/bin/env bats
# Exercises the "Resolve uv extras/groups" step's embedded script exactly as it
# ships in every workflow that carries it — extracted live via
# extract_step_script.py so these tests fail the moment the shipped script
# drifts from what's asserted here.
#
# Why this suite exists at all: examples/hello declares `dev` ONLY under
# [project.optional-dependencies], so every reusable-workflow call in
# self-test.yml exercises the LEGACY packaging shape and nothing else. The
# PEP 735 [dependency-groups] shape — the one that was hard-broken from
# 2026-10-01 to 2026-12-22 — had no coverage whatsoever, which is precisely
# how it shipped. That is the same gap, and the same remedy, as the
# `unit-tests` job comment in self-test.yml describes for sibling-repos.
#
# No network and no uv: the step only reads pyproject.toml and writes
# GITHUB_OUTPUT, so the fixtures below are plain files.

load test_helper

setup() {
  SCRATCH="$(mktemp -d)"
  export GITHUB_OUTPUT="$SCRATCH/gh_output"
  : >"$GITHUB_OUTPUT"
}

teardown() {
  rm -rf "$SCRATCH"
}

# write_pyproject <extras-table-body> <groups-table-body>
# Either body may be empty, in which case that table is omitted entirely.
write_pyproject() {
  local extras="$1" groups="$2"
  {
    echo '[project]'
    echo 'name = "demo"'
    echo 'version = "0.1.0"'
    echo 'requires-python = ">=3.10"'
    echo 'dependencies = []'
    if [ -n "$extras" ]; then
      echo
      echo '[project.optional-dependencies]'
      echo "$extras"
    fi
    if [ -n "$groups" ]; then
      echo
      echo '[dependency-groups]'
      echo "$groups"
    fi
  } >"$SCRATCH/pyproject.toml"
}

# run_step <workflow> <uv-extras> <uv-groups> [auto-extra]
# scan-fix(shellcheck:SC2030,SC2031): env values are passed as prefix
# assignments on the `run bash -c` command itself rather than exported in the
# @test body — see sibling_repos_parsing.bats for the full rationale.
run_step() {
  local wf="$1" uv_extras="$2" uv_groups="$3" auto="${4:-dev}" script
  script="$(extract_step_script "$wf" "Resolve uv extras/groups")"
  cd "$SCRATCH" || return 1
  UV_EXTRAS="$uv_extras" UV_GROUPS="$uv_groups" UV_AUTO_EXTRA="$auto" \
    run bash -c "$script"
}

resolved_extras() { grep '^extras=' "$GITHUB_OUTPUT" | tail -n1 | cut -d= -f2-; }

# --------------------------------------------------------------------------
# The defect itself: a PEP 735 project must never be handed `--extra dev`.
# --------------------------------------------------------------------------

@test "auto: PEP 735 project (dev only in [dependency-groups]) resolves to NO extra" {
  # THE REGRESSION. With the old literal "dev" default this composed
  # `uv sync --frozen --extra dev --group dev`, which uv aborts with
  # "Extra \`dev\` is not defined in the project's \`optional-dependencies\`
  # table" (verified against uv 0.8.13), killing the job at install with every
  # later step skipped.
  write_pyproject "" 'dev = ["pytest"]'
  run_step "python-lint.yml" "auto" "dev"
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "" ]
}

@test "auto: PEP 735 project passing no groups at all still resolves to NO extra" {
  # uv's own default-groups installs a `dev` GROUP with no flag, so this
  # caller shape is correct and must not be given --extra either.
  write_pyproject "" 'dev = ["pytest"]'
  run_step "python-lint.yml" "auto" ""
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "" ]
}

# --------------------------------------------------------------------------
# The opposite direction: flipping the default to "" would have broken these
# SILENTLY (bare `uv sync --frozen` installs the project alone and exits 0).
# --------------------------------------------------------------------------

@test "auto: legacy project (dev only in [project.optional-dependencies]) keeps --extra dev" {
  write_pyproject 'dev = ["pytest"]' ""
  run_step "python-lint.yml" "auto" ""
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "dev" ]
}

@test "auto: project declaring dev in BOTH tables keeps --extra dev" {
  write_pyproject 'dev = ["pytest"]' 'dev = ["pytest"]'
  run_step "python-lint.yml" "auto" "dev"
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "dev" ]
}

@test "auto: project with no optional-dependencies table at all resolves to NO extra" {
  # Previously a hard uv abort for every caller that did not override the
  # default; now a clean no-op.
  write_pyproject "" ""
  run_step "python-lint.yml" "auto" ""
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "" ]
}

@test "auto: python-docs.yml resolves the docs extra, not dev" {
  write_pyproject 'dev = ["pytest"]
docs = ["mkdocs"]' ""
  run_step "python-docs.yml" "auto" "" "docs"
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "docs" ]
}

# --------------------------------------------------------------------------
# Explicit values are validated, never second-guessed.
# --------------------------------------------------------------------------

@test "explicit extras are passed through unchanged when the project declares them" {
  write_pyproject 'dev = ["pytest"]
api = ["fastapi"]' ""
  run_step "python-lint.yml" "dev api" ""
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "dev api" ]
}

@test "explicit empty means no extras (the python-security.yml shape)" {
  write_pyproject 'dev = ["pytest"]' ""
  run_step "python-security.yml" "" ""
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "" ]
}

@test "explicit extra that is actually a PEP 735 group fails naming the right table" {
  write_pyproject "" 'dev = ["pytest"]'
  run_step "python-lint.yml" "dev" "dev"
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error title=Install deps misconfigured"* ]]
  [[ "$output" == *"dependency-groups"* ]]
  [[ "$output" == *"uv-groups"* ]]
}

@test "explicit group that is actually an extra fails naming the right table" {
  write_pyproject 'dev = ["pytest"]' ""
  run_step "python-lint.yml" "" "dev"
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error title=Install deps misconfigured"* ]]
  [[ "$output" == *"optional-dependencies"* ]]
  [[ "$output" == *"uv-extras"* ]]
}

@test "a typo'd extra fails and lists what the project actually declares" {
  write_pyproject 'dev = ["pytest"]' ""
  run_step "python-lint.yml" "devv" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"devv"* ]]
  [[ "$output" == *"'dev'"* ]]
}

@test "auto mixed with explicit extras is rejected, not treated as --extra auto" {
  # The input is split into one --extra per word, so "auto grpc" has no
  # coherent meaning. Without this guard it would become a literal
  # `--extra auto` and fail with a confusing "no such extra: auto".
  write_pyproject 'dev = ["pytest"]
grpc = ["grpcio"]' ""
  run_step "python-lint.yml" "auto grpc" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"never a mix"* ]]
}

@test "a missing pyproject.toml fails loudly rather than resolving to nothing" {
  run_step "python-lint.yml" "auto" ""
  [ "$status" -eq 1 ]
  [[ "$output" == *"no pyproject.toml"* ]]
  [[ "$output" == *"working-directory"* ]]
}

# --------------------------------------------------------------------------
# Portability + drift guards.
# --------------------------------------------------------------------------

@test "the tomllib-less fallback scanner agrees with tomllib on every fixture" {
  # Callers may pin python-version < 3.11, where tomllib does not exist. The
  # fallback line scanner must reach the same verdict, or the fix silently
  # stops applying on exactly those repos.
  write_pyproject 'dev = ["pytest"]' ""
  local script
  script="$(extract_step_script "python-lint.yml" "Resolve uv extras/groups")"
  cd "$SCRATCH" || return 1
  # Hide tomllib by shadowing it with a module that raises on import.
  mkdir -p "$SCRATCH/notoml"
  printf 'raise ImportError("hidden by test")\n' >"$SCRATCH/notoml/tomllib.py"
  PYTHONPATH="$SCRATCH/notoml" UV_EXTRAS="auto" UV_GROUPS="" UV_AUTO_EXTRA="dev" \
    run bash -c "$script"
  [ "$status" -eq 0 ]
  [ "$(resolved_extras)" = "dev" ]
}

@test "all eleven uv-extras workflows carry byte-identical resolution logic" {
  local base other wf
  base="$(extract_step_script "python-lint.yml" "Resolve uv extras/groups")"
  for wf in python-bench.yml python-build.yml python-coverage.yml \
            python-docs.yml python-fmt.yml python-hypothesis.yml \
            python-mutation.yml python-security.yml python-sonar.yml \
            python-test.yml; do
    other="$(extract_step_script "$wf" "Resolve uv extras/groups")"
    [ "$base" = "$other" ]
  done
}

@test "uv-extras defaults to the auto sentinel everywhere except python-security.yml" {
  # Guards against a future "simplification" back to a literal value, which is
  # the defect this whole suite exists to prevent. python-security.yml is the
  # deliberate exception: it audits what SHIPS, so it must install no extras.
  local wf default
  for wf in python-bench.yml python-build.yml python-coverage.yml \
            python-docs.yml python-fmt.yml python-hypothesis.yml \
            python-lint.yml python-mutation.yml python-sonar.yml \
            python-test.yml; do
    default="$(python3 -c "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
print(d[True]['workflow_call']['inputs']['uv-extras']['default'])
" "$(repo_root)/.github/workflows/$wf")"
    [ "$default" = "auto" ]
  done
  default="$(python3 -c "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
print(repr(d[True]['workflow_call']['inputs']['uv-extras']['default']))
" "$(repo_root)/.github/workflows/python-security.yml")"
  [ "$default" = "''" ]
}
