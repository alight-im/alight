import DocKit

/// DocKit conversion of `VM-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-017 — tvmm composes a direct Tarwin boot handoff only from explicit guest-physical extents.", path: "tarwin/decisions/vm/vm-017-tvmm-composes-a-direct-tarwin-boot-handoff-only-b18c5d34")
enum DecisionVM017TvmmComposesADirectTarwinBootB18C5D34 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm composes a direct Tarwin boot handoff only from explicit guest-physical extents. The boot set and handoff occupy aligned, disjoint typed reservations inside one contiguous RAM aperture; machine-owned firmware, kernel, panic, persistent and unusable extents are accepted only as a disjoint set, with overlap rejected rather than resolved by priority. The published memory map preserves those exact types and leaves the remaining RAM usable. TBIB validation mirrors the kernel reader's coverage rules, while serialization delegates to the shared TarwinBoot byte encoder. The composition authenticates no kernel, firmware-table or entropy bytes itself: provenance stays with the boot-chain caller.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.2 requires direct Tarwin boot and section 6.6/Appendix A.1 define the handoff wire format, but not the VMM-internal placement rules. Fail-closed disjoint extents are necessary because a memory map has no overlap priority; copying only through the shared byte encoder prevents host structure layout or endianness from becoming part of the wire contract. Separating placement validation from boot-chain authentication avoids letting a VMM-selected address confer authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 327, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
