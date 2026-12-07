import DocKit

/// DocKit conversion of `IM-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-020 — The composed kernel defines tarwin-panic's tarwin_panic_platform_* symbols in…", path: "tarwin/decisions/im/im-020-the-composed-kernel-defines-tarwin-panic-s-tarwin-d6205301")
enum DecisionIM020TheComposedKernelDefinesTarwinPanicD6205301 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The composed kernel defines `tarwin-panic`'s `tarwin_panic_platform_*` symbols in `tessera/build/tarwin-kernel` (`Panic.swift`, `Arch*.swift`, `TarwinKernelAsm/Platform.S`). The exception dispatch of each architecture panics with the trap frame as context on every disposition it cannot resume, `__stack_chk_fail` enters `tarwin_stack_check_failed`, and a returning kernel thread is an assertion panic. The panic entries are installed in the memory stage, with their storage carved from the metadata extent (IM-017); a fault before that takes `tarwin-panic`'s early path, and a boot refusal still stops the processor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 30.1 and 28.4 state what a panic does but not which component reaches the machine; `tarwin-panic` leaves that to the composition by link-time symbols. Installing after the memory stage is the first point where pinned storage sized by the processor count exists.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Reserving the storage in the image (rejected: its size depends on the processor count); turning every boot refusal into a panic (rejected for now: a refusal before the tables are live cannot reach the panic entries, and one rule for all refusals is clearer than two).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2263, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
