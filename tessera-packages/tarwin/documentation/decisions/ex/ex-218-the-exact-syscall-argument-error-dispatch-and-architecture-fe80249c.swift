import DocKit

/// DocKit conversion of `EX-218` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-218 — The exact syscall argument, error, dispatch and architecture-entry implementation is…", path: "tarwin/decisions/ex/ex-218-the-exact-syscall-argument-error-dispatch-and-architecture-fe80249c")
enum DecisionEX218TheExactSyscallArgumentErrorDispatchFE80249C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The exact syscall argument, error, dispatch and architecture-entry implementation is the separate kernel module `TarwinSyscallExact`; `TarwinSyscallEdge` is only the hosted conformance oracle over it. `TarwinSyscallExact` is part of the system-call layer's kernel-profile gate on all three architectures.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The exact dispatcher is kernel code, while the oracle's variable-length route and register models are hosted conformance code. Keeping them in one module forced the user-trap probe to compile a hand-picked subset of files and left no module boundary a kernel composition could depend on without also compiling hosted code. A separate module makes the dependency exact, removes the probe's special case and lets the kernel profile hold the same dispatch implementation that user-mode exactness tests exercise. Tests: `ExactDispatchTests`, `ExactTrapTests` and `tests/check-kernel-profile.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 123, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
