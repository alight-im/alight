import DocKit

/// DocKit conversion of `PR-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-006 — Probe metadata lives in a canonical .tarwin.probe section of the signed native ELF…", path: "tarwin/decisions/pr/pr-006-probe-metadata-lives-in-a-canonical-tarwin-probe-317caeff")
enum DecisionPR006ProbeMetadataLivesInACanonical317CAEFF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Probe metadata lives in a canonical `.tarwin.probe` section of the signed native ELF image, not a second executable container. The section is exact little-endian binary `TPMF` version 1: hook, architecture, train (`year`, `month`, `week`), the composition's exact kernel-probe hardening/code-model word, verified worst-case cost and up to 64 fixed map entries. Architecture, train and hardening match the running kernel exactly; reserved bytes are zero and the section has no padding or trailing bytes. The compile-service verifier emits the section only after analysis, and attach rereads map entries from the immutable signed bytes rather than trusting user-supplied hook, cost or map scalars.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27 requires a signed native probe whose declared hook and maps match attachment but does not define where those declarations live. ELF remains the image container under TW-021, while one canonical bounded section makes the signed facts unambiguous and keeps parsing in the no-allocation kernel profile. Exact target/train/hardening equality follows the train-private kernel hook layouts and code model; immutable rereading prevents a writable manifest copy from diverging after authentication.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 337, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
