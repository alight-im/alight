import DocKit

/// DocKit conversion of `EX-192` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-192 — The conformance guest seeds its kernel random generator with fixed diagnostic bytes…", path: "tarwin/decisions/ex/ex-192-the-conformance-guest-seeds-its-kernel-random-generator-e9573515")
enum DecisionEX192TheConformanceGuestSeedsItsKernelE9573515 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest seeds its kernel random generator with fixed diagnostic bytes under the debug-QEMU entropy policy and a fixed virtual-machine generation, the arrangement the execution probe already uses.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The System calls suite exercises the `Random.fill` wire contract — the seed copy, the epoch result and the range refusals — not entropy quality, and the guest image never migrates or restores, so a fixed generation is truthful for it. Entropy provenance and reseeding are the security package's own conformance surface; a conformance capture that depended on physical entropy could not be replayed or compared across machines.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 982, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
