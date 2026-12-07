import DocKit

/// DocKit conversion of `LD-112` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-112 — LibTessera is not self-identifying image input.", path: "tarwin/decisions/ld/ld-112-libtessera-is-not-self-identifying-image-input-the-2ee155c7")
enum DecisionLD112LibtesseraIsNotSelfIdentifyingImage2EE155C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTessera is not self-identifying image input. The trusted dependency-resolution composition passes an explicit image-load role when installing it, and the loader then requires a system-profile framework with exactly one nonempty executable PT_LOAD whose memory bytes fit the reservation. The per-process registration carries that exact final-bias interval as the process system-call range; ordinary images carry none.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §10.1 requires the loader to record LibTessera's code range in every process but does not say how the loader knows which dependency is LibTessera or how a multi-segment image forms one range. Trusting bytes inside the image would let a malicious image claim syscall authority, so module identity must come from the already trusted dependency-resolution path. Requiring one executable segment preserves the spec's singular range rather than inventing a multi-range syscall admission state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1586, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
