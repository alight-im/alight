import DocKit

/// DocKit conversion of `PN-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-033 — The linked kernel's panic entries are a second module, TarwinPanicEntry, over one…", path: "tarwin/decisions/pn/pn-033-the-linked-kernel-s-panic-entries-are-a-bc177caa")
enum DecisionPN033TheLinkedKernelSPanicEntriesBC177CAA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The linked kernel's panic entries are a second module, `TarwinPanicEntry`, over one installation that boot builds in pinned memory it provides (the panic state, the image kind, the stop budget and the per-CPU capture area). The entries reach the machine through link-time C symbols `tarwin_panic_platform_*` that the kernel composition defines; only C-representable values cross (the cause as its PN-002 encoding), and the record writer reads the capture area back through `withPanicState`. A panic raised before the installation exists masks interrupts, publishes its cause, resets through firmware and halts, with no capture and no record; a second CPU arriving meanwhile halts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Callers of a panic (trap handlers, `__stack_chk_fail`, assertion sites) have no object to call it on, so the state has to be one global, and it cannot be allocated. Symbols keep the dependency direction of §36.1: this package depends only on `kcore`, and the platform is resolved by the linker. Before the capture area exists there is nowhere to record registers, but a reset through `tarboot` still counts the failed boot against the slot (PN-011).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2797, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
