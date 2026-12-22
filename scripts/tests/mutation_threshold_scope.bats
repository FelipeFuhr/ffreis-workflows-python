#!/usr/bin/env bats
# Exercises python-mutation.yml's "Compute score and enforce threshold" step
# exactly as it ships — extracted live via extract_step_script.py — against a
# synthetic .mutmut-cache, so these tests fail the moment the shipped scorer
# drifts from what's asserted here.
#
# What this guards: `in-diff` narrows mutation to the PR's changed FILES, each
# mutated in full, but `threshold` is a floor under a WHOLE-REPO average.
# Reusing it for an in-diff run asserts "every individually-touched file is at
# or above the repo mean" — false by construction for any below-average file.
# Measured in the field: a rename PR touching nine string literals with zero
# logic change scored 86/267 = 32% against `threshold: 45`, on files at 92% and
# 100% LINE coverage. The fixtures below use those exact numbers.
#
# No mutmut and no network: the scorer only reads .mutmut-cache (sqlite) and
# writes GITHUB_OUTPUT.

load test_helper

setup() {
  SCRATCH="$(mktemp -d)"
  export GITHUB_OUTPUT="$SCRATCH/gh_output"
  : >"$GITHUB_OUTPUT"
}

teardown() {
  rm -rf "$SCRATCH"
}

# seed_cache <killed> <survived>
seed_cache() {
  python3 - "$SCRATCH/.mutmut-cache" "$1" "$2" <<'PYEOF'
import sqlite3, sys
path, killed, survived = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
conn = sqlite3.connect(path)
conn.execute("CREATE TABLE mutant (status TEXT)")
conn.executemany(
    "INSERT INTO mutant VALUES (?)",
    [("ok_killed",)] * killed + [("bad_survived",)] * survived,
)
conn.commit()
conn.close()
PYEOF
}

# run_scorer <threshold> <in-diff-threshold> <in-diff-active>
# scan-fix(shellcheck:SC2030,SC2031): prefix assignments rather than exports —
# see sibling_repos_parsing.bats for the rationale.
run_scorer() {
  local threshold="$1" in_diff_threshold="$2" in_diff_active="$3" script
  script="$(extract_step_script "python-mutation.yml" "Compute score and enforce threshold")"
  cd "$SCRATCH" || return 1
  THRESHOLD="$threshold" IN_DIFF_THRESHOLD="$in_diff_threshold" \
    IN_DIFF_ACTIVE="$in_diff_active" MUTMUT_RC=1 DIFF_RESULT=ok \
    run bash -c "$script"
}

@test "in-diff run with in-diff-threshold set uses it, not the whole-repo threshold" {
  seed_cache 86 181   # 32%
  run_scorer 45 30 true
  [ "$status" -eq 0 ]
  [[ "$output" == *"Using in-diff-threshold 30%"* ]]
  [[ "$output" == *"Threshold: 30%"* ]]
  [[ "$output" == *"scope: changed files only"* ]]
}

@test "in-diff run with in-diff-threshold unset warns that the fallback is wrong" {
  # Must still FAIL (it is a gate), but must say WHY the number is the wrong
  # one rather than implying a regression.
  seed_cache 86 181
  run_scorer 45 -1 true
  [ "$status" -eq 1 ]
  [[ "$output" == *"Mutation threshold scope mismatch"* ]]
  [[ "$output" == *"incorrect by construction"* ]]
  [[ "$output" == *"improve it"* ]]
}

@test "in-diff failure message disclaims regression and says the scope" {
  seed_cache 86 181
  run_scorer 45 30 false   # whole-repo, so it fails against 45
  [ "$status" -eq 1 ]
  [[ "$output" == *"scope: whole-repo"* ]]
  # The in-diff-only disclaimer must NOT appear on a whole-repo run.
  [[ "$output" != *"not by itself evidence of a regression"* ]]
}

@test "in-diff failure at the same score carries the not-a-regression disclaimer" {
  seed_cache 86 181
  run_scorer 45 40 true    # in-diff, still below its own floor
  [ "$status" -eq 1 ]
  [[ "$output" == *"not by itself evidence of a regression"* ]]
  [[ "$output" == *"base commit"* ]]
}

@test "a whole-repo run IGNORES in-diff-threshold (the strict sweep stays strict)" {
  # in-diff is ignored on non-pull_request events, so a caller that sets both
  # must not have its scheduled full sweep silently loosened to the
  # incremental floor.
  seed_cache 50 50    # 50%
  run_scorer 60 10 false
  [ "$status" -eq 1 ]
  [[ "$output" == *"Threshold: 60%"* ]]
  [[ "$output" == *"scope: whole-repo"* ]]
}

@test "an empty diff still short-circuits to a pass before any threshold logic" {
  # Regression guard on the pre-existing in-diff early-exit branch: it must be
  # checked before the missing-cache hard-fail, and the new threshold
  # selection must not have displaced it. No cache is seeded here.
  local script
  script="$(extract_step_script "python-mutation.yml" "Compute score and enforce threshold")"
  cd "$SCRATCH" || return 1
  THRESHOLD=45 IN_DIFF_THRESHOLD=-1 IN_DIFF_ACTIVE=true MUTMUT_RC="" DIFF_RESULT=empty \
    run bash -c "$script"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Nothing to mutate"* ]]
  [ "$(grep '^score=' "$GITHUB_OUTPUT" | tail -n1)" = "score=100" ]
}

@test "a missing .mutmut-cache is still a hard FAIL, not a vacuous pass" {
  # The other pre-existing contract this step enforces: "a gate that cannot
  # measure must FAIL, never pass."
  run_scorer 45 30 true
  [ "$status" -eq 1 ]
  [[ "$output" == *"Mutation harness failed"* ]]
  [ "$(grep '^score=' "$GITHUB_OUTPUT" | tail -n1)" = "score=0" ]
}

@test "the in-diff log line says FILES, not lines" {
  # The step printed "Mutating only lines changed by this PR" while mutating
  # whole files — the mislabel that led callers to reuse the whole-repo floor.
  # Asserted against the `echo` STATEMENT only: the surrounding comment quotes
  # the old wording deliberately, to explain what was wrong with it.
  local script echoed
  script="$(extract_step_script "python-mutation.yml" "Compute PR diff for --paths-to-mutate")"
  echoed="$(printf '%s\n' "$script" | grep '^ *echo "Mutating')"
  [ -n "$echoed" ]
  [[ "$echoed" != *"lines changed by this PR"* ]]
  [[ "$echoed" == *"FILES changed by this PR"* ]]
}
