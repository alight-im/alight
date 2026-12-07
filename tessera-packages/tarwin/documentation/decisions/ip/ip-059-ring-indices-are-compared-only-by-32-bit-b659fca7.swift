import DocKit

/// DocKit conversion of `IP-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-059 — Ring indices are compared only by 32-bit difference (Appendix A.4, TW-033).", path: "tarwin/decisions/ip/ip-059-ring-indices-are-compared-only-by-32-bit-b659fca7")
enum DecisionIP059RingIndicesAreComparedOnlyByB659FCA7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ring indices are compared only by 32-bit difference (Appendix A.4, TW-033). A consumer accepts a producer index when `producer - consumed <= count` and the index it last accepted lies in that same span; a producer accepts a consumer index when it lies between the one last accepted and its own. A completion port retires a packet published at index `p` when the consumer is no further behind the producer than `p` is. There is no terminal state: `RingStep.exhausted` and `SubmissionStop.exhausted` are never produced and stay declared only while the HID, USB, ring-fuzz and LibTessera packages still name them in a switch. `RingEndpoint.init(fresh:)` still requires every index and idle flag to be zero, which is what `RingMapping` writes; the package-internal initializer that attaches an empty ring at another index exists so the tests can start a ring a few entries short of 2^32, and a completion port takes its starting index from the ring it first publishes to.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The appendix now defines the wrap but not how an implementation tells a legal index from one that moved backwards or overfilled the ring; with at most 65,536 entries both spans are far below 2^31, so membership in a span by difference is exact and no index is ambiguous. Keeping the zero rule for a fresh attach keeps the admission of a new mapping as strict as before, since nothing in the system hands a ring over at a nonzero index.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1789, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
