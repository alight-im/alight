# Tarwin documentation

This directory is the documentation lane's canonical index for the Tarwin
implementation. It separates three kinds of material that are easy to confuse:

- [coverage.md](coverage.md) — the requirement-by-requirement evidence ledger.
  It records what exists, what the evidence does not prove and what remains
  before a requirement can be called implemented.
- The DocKit implementation-decision guides under `docs/tessera-packages`.
  Entries
  record the exact mechanism chosen where the specification leaves a design
  choice, together with the reason and the tests that pin it.
- [spec-audit.md](spec-audit.md) — the rolling audit of landed implementation
  evidence against the specification. It is a historical and current-state
  audit trail, not an operator guide.
- [validation.md](validation.md) — the operator guide for repeating boot,
  hosted user-mode, macOS integration, conformance and release-packaging
  validation without mistaking one evidence class for another.

Package-owned specifications and wire formats remain beside their packages.
In particular, the end-to-end boot harness owns
[../conformance/e2e/README.md](../conformance/e2e/README.md) and the generated
boundary ledger
[../conformance/e2e/boundaries.tsv](../conformance/e2e/boundaries.tsv); release
packaging owns [../packaging/README.md](../packaging/README.md). This index
links those documents rather than copying their detailed contracts.

## Status discipline

Tarwin is still release-blocked. Hosted user-mode execution on macOS is real
development evidence, but it is not native hardware acceptance and not a
substitute for the reference-ISA conformance and performance gates. QEMU boots
that stop at a recorded implementation boundary are evidence of the current
boundary, not evidence that the rest of the chain works. A tool or emulator
missing from a host produces missing harness evidence, not a passing result.

When implementation behavior or validation harnesses change, update the
relevant package document and the appropriate ledger in this directory in the
same request. Do not edit `conformance/e2e/boundaries.tsv` by hand; it is
rewritten only by the boot harness's recording mode when a boot boundary has
actually moved.
