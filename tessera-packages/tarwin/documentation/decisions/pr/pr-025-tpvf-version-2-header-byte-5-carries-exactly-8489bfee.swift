import DocKit

/// DocKit conversion of `PR-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-025 — TPVF version 2 header byte 5 carries exactly three required compiler-mode evidence…", path: "tarwin/decisions/pr/pr-025-tpvf-version-2-header-byte-5-carries-exactly-8489bfee")
enum DecisionPR025TpvfVersion2HeaderByte58489BFEE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TPVF version 2 header byte 5 carries exactly three required compiler-mode evidence bits: Embedded Swift, strict concurrency checking and the kernel code model. The writer always emits all three; parsing rejects any other value before term analysis, binding comparison, ELF emission or signing, even when the compile-input binding was recomputed for the malformed artifact.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 27.2 and 27.4 make Embedded Swift, strict concurrency checking and the kernel code model part of the probe profile. Unlike control-flow terms, these facts cannot be re-derived by the compile service from the postorder DAG. They must therefore be explicit compiler evidence in the canonical artifact rather than an out-of-band service convention. Because the artifact header is inside the PR-024 binding preimage, a complete artifact cannot mix mode evidence from one compilation with terms or native code from another; rejecting incomplete or unknown mode bits independently prevents a recomputed binding from laundering artifact evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 356, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
