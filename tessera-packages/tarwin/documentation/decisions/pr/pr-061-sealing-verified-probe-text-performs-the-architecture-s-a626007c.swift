import DocKit

/// DocKit conversion of `PR-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-061 — Sealing verified probe text performs the architecture's instruction-fetch…", path: "tarwin/decisions/pr/pr-061-sealing-verified-probe-text-performs-the-architecture-s-a626007c")
enum DecisionPR061SealingVerifiedProbeTextPerformsTheA626007C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sealing verified probe text performs the architecture's instruction-fetch synchronization before any writable-to-executable permission change, and failure leaves the text unsealed. Signature verification also proves the resident image disjoint from the detached signature, public-key halves, canonicalization scratch and cryptographic work area before hashing or copying evidence, while helper-vector installation is audited byte-for-byte before the vector is made read-only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 makes the exact signed bytes executable and section 27.2 makes helpers the probe's only kernel reach. A permission change alone does not prove every CPU fetches the bytes just written on architectures with incoherent instruction and data caches, and an overlapping verification workspace could rewrite the evidence being authenticated. Exact helper-vector comparison catches corruption or partial installation before the sandbox boundary is sealed rather than letting image bytes supply kernel entry addresses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3075, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
