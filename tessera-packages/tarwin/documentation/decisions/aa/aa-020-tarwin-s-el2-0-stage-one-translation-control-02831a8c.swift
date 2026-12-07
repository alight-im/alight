import DocKit

/// DocKit conversion of `AA-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-020 — Tarwin's EL2&0 stage-one translation control fixes both input halves at 48 bits and the…", path: "tarwin/decisions/aa/aa-020-tarwin-s-el2-0-stage-one-translation-control-02831a8c")
enum DecisionAA020TarwinSEl20StageOne02831A8C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Tarwin's EL2&0 stage-one translation control fixes both input halves at 48 bits and the granule at 16 KiB, with inner-shareable write-back/write-allocate table walks, no top-byte ignore and no hardware dirty/affinity updates. On a 52-bit physical machine the output-size field remains 48 bits because the architecture implementation deliberately does not use FEAT_LPA2 descriptors; physical frames at or above 2^48 are outside the kernel physical map. Permission indirection is programmed only after machine-wide FEAT_TCR2 and FEAT_S1PIE evidence, and direct translation writes TCR2 as zero when the register exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification mandates the 16 KiB granule and W1 permission-indirection encoding but does not fix table-walk cacheability, physical-address-width degradation, or initial control-register construction. A fixed complete TCR value avoids inheriting unknown firmware bits; truncating the output width is safe only because frames outside it are never represented, and requiring both TCR2 and S1PIE closes the gap between an architected control register and a meaningful permission-indirection encoding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1480, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
