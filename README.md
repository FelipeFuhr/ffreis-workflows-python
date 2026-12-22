# ffreis-platform-workflows-python

<!-- ffreis-badges:start -->
[![CI](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/FelipeFuhr/ffreis-badges/main/badges/ffreis-workflows-python/ci.json)](https://github.com/FelipeFuhr/ffreis-workflows-python/actions) [![Latest version](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/FelipeFuhr/ffreis-badges/main/badges/ffreis-workflows-python/version.json)](https://github.com/FelipeFuhr/ffreis-workflows-python/releases) [![License](https://img.shields.io/endpoint?url=https://raw.githubusercontent.com/FelipeFuhr/ffreis-badges/main/badges/ffreis-workflows-python/license.json)](https://github.com/FelipeFuhr/ffreis-workflows-python/blob/main/LICENSE)
<!-- ffreis-badges:end -->

Reusable GitHub Actions workflows for Python projects in the ffreis organisation.


All workflows use `on: workflow_call:` and should be consumed from other repos by pinning to a specific commit SHA for reproducibility and security. Example:

```yaml
uses: ffreis/ffreis-platform-workflows-python/.github/workflows/<file>.yml@<sha>
```

Replace `<sha>` with the latest commit SHA from the target workflow repository. Avoid using @main or @vX tags for production workflows.

---

## Workflows

| File | Purpose | Key Inputs |
|------|---------|------------|
| `python-fmt.yml` | `ruff format --check` | `python-version`, `working-directory`, `source-dirs`, `uv-extras` |
| `python-lint.yml` | `ruff check` + `mypy` | `python-version`, `working-directory`, `source-dirs`, `mypy-dirs`, `uv-extras` |
| `python-test.yml` | `pytest` unit + integration tests | `python-version`, `working-directory`, `uv-extras`, `uv-groups`, `test-dir`, `pytest-args`, `timeout-minutes`, `sibling-repos`, `coverage-min`, `integration-test-dir`, `integration-coverage-min`, `runner` |
| `python-build.yml` | Matrix build (OS x Python) | `python-versions`, `os-list`, `uv-extras`, `test-dir`, `build-command` |
| `python-security.yml` | `pip-audit` CVE scan | `python-version`, `working-directory` |
| `python-coverage.yml` | `pytest-cov` + Codecov upload | `python-version`, `working-directory`, `uv-extras`, `coverage-command`, `coverage-file`, `codecov-flags`, `codecov-name`; secret `CODECOV_TOKEN` |
| `python-container.yml` | Container image build (podman/docker) + smoke test | `image-name` (required), `containerfile`, `context`, `build-args` |
| `python-lock-sync.yml` | Assert `uv.lock` is not stale (`uv lock --check`) | `python-version`, `working-directory` |
| `python-hypothesis.yml` | Hypothesis property-based tests | `python-version`, `working-directory`, `uv-extras`, `test-dir`, `timeout-minutes`, `hypothesis-profile` |
| `python-semgrep.yml` | Semgrep SAST | `working-directory`, `config` |
| `python-docs.yml` | Build docs (mkdocs/sphinx) | `python-version`, `working-directory`, `uv-extras`, `docs-command` |
| `python-bench.yml` | `pytest-benchmark`, uploads JSON artifact | `python-version`, `working-directory`, `uv-extras`, `bench-dir`, `timeout-minutes` |

---

## Dev dependencies: `uv-extras` and `uv-groups`

Python has two ways to declare dev dependencies, and these workflows support
both. **You normally need to pass neither input.**

| Your `pyproject.toml` declares | Pass | What installs |
|---|---|---|
| `dev` under `[dependency-groups]` (PEP 735) | nothing | uv installs the `dev` group via its own `default-groups` |
| `dev` under `[project.optional-dependencies]` | nothing | `uv-extras` defaults to `auto`, which detects the `dev` extra and passes `--extra dev` |
| both | nothing | `--extra dev` (plus the implicit group) |
| an extra under a different name | `uv-extras: "api grpc"` | exactly those |
| nothing, deliberately (lean env) | `uv-extras: ""` | the project alone |

`uv-extras` defaults to the sentinel **`auto`** rather than to a literal value,
because no literal is correct for both styles and both wrong answers are bugs
this repo has shipped:

- A literal `"dev"` (the default through **v1.7.0**) composed an **invalid**
  command for every PEP 735 caller. Passing only `uv-groups: "dev"` still
  inherited `--extra dev`, giving `uv sync --frozen --extra dev --group dev`,
  which uv aborts with ``Extra `dev` is not defined in the project's
  `optional-dependencies` table`` (exit 2). The job died at install with every
  later step **skipped** — so gates went red reporting results they never
  measured. This silently disabled the mutation gate in two repos for ~12 weeks.
- A literal `""` breaks the opposite caller, and **silently**: extras are never
  implicit in uv, so a legacy caller relying on the default would install the
  project alone, exit 0, then lint/test a partial environment.

An **explicit** value is never second-guessed, only validated. A name that is
absent from `[project.optional-dependencies]` fails in the `Resolve uv
extras/groups` step naming the real cause — wrong table, or a typo — instead of
leaving you uv's symptom-only abort. `auto` must stand alone; `"auto grpc"` is
rejected.

`python-security.yml` is the deliberate exception: it defaults to `""` because
it audits what actually *ships*.

---

## Mutation testing: pick the threshold that matches the scope

`python-mutation.yml` has two thresholds, because it has two scopes.

| Input | Scope | Use for |
|---|---|---|
| `threshold` | whole repo (`paths-to-mutate`) | the `schedule:`/dispatch full sweep |
| `in-diff-threshold` | only the `.py` **files** a PR changed, each mutated in full | the `in-diff: true` PR job |

Reusing `threshold` for an `in-diff` run is **wrong by construction**, not
merely mistuned: it is a floor under a whole-repo *average*, so applying it to a
handful of touched files asserts *"every individually-touched file is at or
above the repo mean"* — false by definition for any below-average file, and it
fails on a *file* rather than on the *change*. Measured: a rename PR touching
nine string literals with zero logic change scored 86/267 = **32%** against
`threshold: 45`, on files at 92% and 100% *line* coverage.

It also creates a **perverse incentive**: touching a weak file *in order to
improve it* pulls it into scope and is penalised for the weakness it is there to
fix. A lower number blunts this; only a no-regression gate or real line-level
scoping removes it, and mutmut supports neither at any version.

Leaving `in-diff-threshold` unset falls back to `threshold` and emits a loud
warning rather than failing, so existing callers keep working.

```yaml
  mutation:                 # full sweep
    if: github.event_name != 'pull_request'
    uses: ...@<sha>
    with: { paths-to-mutate: "app", threshold: 45 }
  mutation-incremental:     # PR gate
    if: github.event_name == 'pull_request'
    uses: ...@<sha>
    with: { paths-to-mutate: "app", in-diff: true, threshold: 45, in-diff-threshold: 30 }
```

---

## Usage Examples

### Format check

```yaml
jobs:
  fmt:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-fmt.yml@<sha> # latest
    with:
      source-dirs: "src tests"
```

### Lint (ruff + mypy)

```yaml
jobs:
  lint:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-lint.yml@<sha> # latest
    with:
      source-dirs: "src tests"
      mypy-dirs: "src"
```

### Unit tests

```yaml
jobs:
  test:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-test.yml@<sha> # latest
    with:
      test-dir: "tests/unit_tests"
      pytest-args: "-q --tb=short"
```

### Unit + integration coverage gates

`coverage-min` and `integration-coverage-min` are independent, opt-in gates
(each defaults to `0` = no enforcement, no extra cost). Setting
`integration-coverage-min` above `0` runs a second, separate pytest+coverage
invocation against `integration-test-dir`; if that directory doesn't exist
yet, the step logs a message and exits `0` instead of failing the job — safe
to enable fleet-wide before every repo has integration tests.

```yaml
jobs:
  test:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-test.yml@<sha> # latest
    with:
      test-dir: "tests/unit_tests"
      coverage-min: 75
      integration-test-dir: "tests/integration_tests"
      integration-coverage-min: 75
```

### Matrix build

```yaml
jobs:
  build:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-build.yml@<sha> # latest
    with:
      python-versions: '["3.13","3.11","3.10"]'
      os-list: '["ubuntu-latest","macos-latest"]'
```

### Security audit (scheduled weekly)

```yaml
on:
  schedule:
    - cron: "0 9 * * 1"
  workflow_dispatch:

jobs:
  security:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-security.yml@<sha> # latest
```

### Coverage + Codecov

```yaml
jobs:
  coverage:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-coverage.yml@<sha> # latest
    with:
      coverage-command: "uv run pytest --cov=src --cov-report=xml tests/unit_tests"
    secrets:
      CODECOV_TOKEN: ${{ secrets.CODECOV_TOKEN }}
```

### Container build

```yaml
jobs:
  container:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-container.yml@<sha> # latest
    with:
      image-name: "my-app:latest"
      containerfile: "Containerfile"
```

### Lock sync check

```yaml
jobs:
  lock-sync:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-lock-sync.yml@<sha> # latest
```

### Hypothesis property tests

```yaml
jobs:
  hypothesis:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-hypothesis.yml@<sha> # latest
    with:
      test-dir: "tests/hypothesis_tests"
      hypothesis-profile: "ci"
```

### Semgrep SAST

```yaml
jobs:
  semgrep:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-semgrep.yml@<sha> # latest
    with:
      config: "auto"
```

### Docs build

```yaml
jobs:
  docs:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-docs.yml@<sha> # latest
    with:
      docs-command: "uv run mkdocs build --strict"
      uv-extras: "docs"
```

### Benchmarks (scheduled)

```yaml
on:
  schedule:
    - cron: "0 3 * * 0"
  workflow_dispatch:

jobs:
  bench:
    uses: ffreis/ffreis-platform-workflows-python/.github/workflows/python-bench.yml@<sha> # latest
    with:
      bench-dir: "benchmarks/"
```

---

## Conventions

- `actions/checkout@de0fac2e4500dabe0009e67214ff5f5447ce83dd # v6`
- `actions/setup-python@a309ff8b426b58ec0e2a45f0f869d46889d02405 # v6.2.0`
- `astral-sh/setup-uv@eac588ad8def6316056a12d4907a9d4d84ff7a3b` (pinned SHA)
- All multi-line `run:` blocks begin with `set -euo pipefail`
- `uv.lock` presence is asserted before every `uv sync`
- `permissions: contents: read` on all jobs
- `concurrency` is intentionally omitted from reusable workflows — callers control it
