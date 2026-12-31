#!/usr/bin/env bash
# Local validation entry point matching the CI static job.
#
# Optional tools are used when available:
#   - action-validator (validates action.yml)
#   - actionlint (lints .github/workflows/*.yml)
#   - shellcheck (static analysis for shell scripts)
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

bash -n scripts/run-axiom.sh
bash -n scripts/lib/exit_projection.sh
bash -n scripts/lib/ci_authority.sh
bash -n scripts/lib/ci_contract.sh
bash -n scripts/lib/ci_diagnostics.sh
bash -n scripts/lib/ci_capsule.sh
bash -n scripts/lib/ci_bundle.sh
bash -n scripts/lib/ci_runtime.sh
bash -n scripts/lib/ci_replay.sh
bash -n scripts/lib/ci_replay_closure.sh
bash -n tests/test_exit_projection.sh
bash -n tests/test_ci_diagnostics.sh
bash -n tests/test_ci_authority.sh
bash -n tests/test_ci_contract.sh
bash -n tests/test_ci_capsule.sh
bash -n tests/test_ci_bundle.sh
bash -n tests/test_ci_runtime.sh
bash -n tests/test_ci_replay.sh
bash -n tests/test_ci_replay_closure.sh
bash -n scripts/validate.sh
# Published claim-form fixture examples must stay canonical IRExpr: bare
# "true" is not in the closed IRExpr grammar (it classifies MALFORMED_CLAIM_IR).
if grep -n '"expression": "true"' .github/workflows/*.yml; then
  echo "non-canonical claim-form fixture: use e.g. BIN(boEq,V(n:BV64),L(5))" >&2
  exit 1
fi
bash tests/test_exit_projection.sh
bash tests/test_ci_diagnostics.sh
bash tests/test_ci_authority.sh
bash tests/test_ci_contract.sh
bash tests/test_ci_capsule.sh
bash tests/test_ci_bundle.sh
bash tests/test_ci_runtime.sh
bash tests/test_ci_replay.sh
bash tests/test_ci_replay_closure.sh

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -x -S warning \
    scripts/run-axiom.sh scripts/lib/exit_projection.sh scripts/lib/ci_authority.sh \
    scripts/lib/ci_contract.sh \
    scripts/lib/ci_diagnostics.sh scripts/lib/ci_capsule.sh \
    scripts/lib/ci_bundle.sh scripts/lib/ci_runtime.sh \
    scripts/lib/ci_replay.sh scripts/lib/ci_replay_closure.sh \
    tests/test_exit_projection.sh \
    tests/test_ci_authority.sh \
    tests/test_ci_diagnostics.sh tests/test_ci_contract.sh \
    tests/test_ci_capsule.sh tests/test_ci_bundle.sh \
    tests/test_ci_runtime.sh tests/test_ci_replay.sh \
    tests/test_ci_replay_closure.sh scripts/validate.sh
  echo "shellcheck: ok"
else
  echo "shellcheck: not installed (skipped)" >&2
fi

if command -v action-validator >/dev/null 2>&1; then
  action-validator action.yml
  echo "action-validator: ok"
else
  echo "action-validator: not installed (skipped)" >&2
fi

if command -v actionlint >/dev/null 2>&1; then
  actionlint
  echo "actionlint: ok"
else
  echo "actionlint: not installed (skipped)" >&2
fi
