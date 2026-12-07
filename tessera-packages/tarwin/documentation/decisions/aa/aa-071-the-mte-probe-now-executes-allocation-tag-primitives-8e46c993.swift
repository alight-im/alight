import DocKit

/// DocKit conversion of `AA-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-071 — The MTE probe now executes allocation-tag primitives through real tagged-memory…", path: "tarwin/decisions/aa/aa-071-the-mte-probe-now-executes-allocation-tag-primitives-8e46c993")
enum DecisionAA071TheMteProbeNowExecutesAllocation8E46C993 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The MTE probe now executes allocation-tag primitives through real tagged-memory translations before the context-switch half. It runs EL2 as the EL2&0 host, identity-maps QEMU RAM with the mandatory 16 KiB granule and MAIR attribute 4 (`0xf0`, Normal Tagged), then proves LDG/STG, bulk zero-and-tag data erasure and tagging, and save/restore of the packed 512-byte tag image for every granule of a 16 KiB page. WXN is clear in this probe's identity map because the probe does not perform the production upper-half permission transition; this is harness-only and does not weaken any kernel mapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Allocation-tag instructions do not prove their behavior when the addressed memory is not translated as tagged memory, and hosted tests can otherwise check only Tarwin's packed-tag arithmetic. This probe executes the architectural instructions and memory-type contract on QEMU while still keeping policy out of the architecture primitive. The LDG/STG and packed-image round trip is the exact layout tarwin-mm later relies on for page-tag preservation; a byte-order, granule-count or instruction-selection mistake fails before any integration depends on it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2716, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
