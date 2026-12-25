# ADR-0001: Composite Action as the GitHub Integration Mechanism

## Status

Accepted — 2026-12-25

## Context

Axiom Core (`Archright/Axiom`) owns verification semantics and publishes
official binary release bundles (`vX.Y.Z`) with a tarball, manifest, checksums,
and artifact attestation. This repository is a separate Platform Integration
Adapter (see Core's `docs/agents/operations.md` for the boundary).

We need a minimal GitHub surface that:

- runs the pinned official Axiom release against a caller repository;
- keeps Axiom Core as the single verification authority;
- does not require hosting a service, a GitHub App, or a privileged token;
- is cheap to audit and test;
- does not expose interfaces that Core has not contracted.

Alternatives considered:

1. **JavaScript Action** — requires a bundled `dist/` and a Node runtime
   dependency chain, which adds an opaque built-artifact surface to audit. Rejected.
2. **Standalone distributed executable** — would need its own release pipeline,
   signing, and cross-platform builds, duplicating the supply chain. Rejected.
3. **Reusable workflow** — viable for richer job orchestration, but it forces
   the caller's job layout and permissions, and reusable workflow references must
   be SHA-pinned. Deferred; a Composite Action composes into callers more
   directly and can coexist with a workflow later.
4. **Checks API / GitHub App** — requires a privileged App, installation
   management, and check-run lifecycle handling. Native Actions job checks
   already satisfy the required-status-check use case. Rejected.
5. **SaaS / server / dashboard** — out of scope; adds a hosted trust and state
   surface with no contractual need. Rejected.

## Decision

Adopt a **Composite Action** (`action.yml`) with:

- `runs.using: composite` and an explicit `shell: bash` step;
- a thin, auditable bash wrapper (`scripts/run-axiom.sh`) with a pure, unit-tested
  exit-projection library (`scripts/lib/exit_projection.sh`);
- inputs limited to the verified release tag, the proposals document path, and
  the diagnostic artifact name;
- outputs limited to the raw exit code, a mechanical exit-state projection, and
  the proof-state path;
- upload of an **Axiom CI Diagnostic Artifact** via a SHA-pinned
  `actions/upload-artifact`.

The Action treats the official tarball's artifact attestation as the trust root
and binds manifest fields and the extracted binary to it. It never re-derives
Axiom verdicts.

## Consequences

Positive:

- No Node build artifact; the whole adapter is reviewable as text.
- Caller controls workflow, triggers, permissions, and checkout.
- Native job status serves as the required check.
- Easy to unit test the projection logic locally.

Negative / constraints:

- Bash + common Linux tools are required; initial support is `linux-x86_64`
  only.
- Composite actions cannot read the `secrets` context; any secret must be passed
  explicitly.
- The `gh` CLI and `jq` must exist on the runner (standard on GitHub-hosted
  ubuntu runners).
- Core prerequisites (dynamic subject binding, canonical external-subject
  report, runtime provisioning, evidence distribution) remain blockers for
  features beyond the minimal slice.

## Follow-up

Revisit a reusable workflow only if job orchestration or mandatory job layout
becomes a requirement. Revisit an `--artifact`-style richer diagnostic only
after Core publishes the related interfaces.
