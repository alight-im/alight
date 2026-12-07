import DocKit

/// DocKit conversion of `LD-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-099 — Apply the 182-day leaf-validity ceiling only when independent signer evidence…", path: "tarwin/decisions/ld/ld-099-apply-the-182-day-leaf-validity-ceiling-only-aa2ce6c7")
enum DecisionLD099ApplyThe182DayLeafValidityAA2CE6C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Apply the 182-day leaf-validity ceiling only when independent signer evidence classifies the chain as developer-signed. Generic certificate-chain validation takes that classification as an explicit input; it never infers signer class from certificate subjects, key algorithms or image-controlled bytes. Release, device and enrolled-platform chains still require ordinary time validity but do not acquire the developer-only ceiling.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.3 limits developer certificates to at most 182 days but does not impose that duration on the other signer classes. Making the ceiling unconditional rejects conforming non-developer chains, while deriving class from certificate contents would let the evidence classify itself; explicit independent classification is the narrow boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1451, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
