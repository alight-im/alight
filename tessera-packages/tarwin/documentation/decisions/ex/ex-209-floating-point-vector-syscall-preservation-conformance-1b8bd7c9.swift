import DocKit

/// DocKit conversion of `EX-209` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-209 — Floating-point/vector syscall-preservation conformance treats the architecture-supplied…", path: "tarwin/decisions/ex/ex-209-floating-point-vector-syscall-preservation-conformance-1b8bd7c9")
enum DecisionEX209FloatingPointVectorSyscallPreservationConformance1B8BD7C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Floating-point/vector syscall-preservation conformance treats the architecture-supplied ordinary frame as one opaque exact byte string: every byte, including control/status state and optional-width lanes, is a non-result byte and any single mutation is a violation. Lazy SVE/SME/AMX state is a per-thread bit mask entered only by architectural first use; first use traps once, later use never traps again, migration copies the mask bitwise, and a switch plan always includes ordinary state but exactly the used optional units.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §10.2 requires every floating-point and vector register preserved while §11.3 makes ordinary state eager and the named extended units lazy, but the architectures' frame widths and register counts vary. Opaque whole-frame equality is the only comparison that does not omit state unknown to the conformance harness. A used-unit mask is the smallest fixed-capacity implementation of the lazy rule; unknown mask bits are malformed kernel state rather than a request to save more ordinary state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3022, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
