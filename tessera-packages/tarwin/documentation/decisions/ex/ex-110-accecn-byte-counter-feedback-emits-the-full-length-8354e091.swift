import DocKit

/// DocKit conversion of `EX-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-110 — AccECN byte-counter feedback emits the full length-11 order-0 TCP option whenever byte…", path: "tarwin/decisions/ex/ex-110-accecn-byte-counter-feedback-emits-the-full-length-8354e091")
enum DecisionEX110AccecnByteCounterFeedbackEmitsThe8354E091 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AccECN byte-counter feedback emits the full length-11 order-0 TCP option whenever byte feedback is owed, while the decoder accepts both RFC 9768 orders and every legal truncated field prefix. The receiver counts only payload octets on acceptable non-SYN packets; the sender independently decodes each present 24-bit counter with forward modulo arithmetic, and exact ECEB deltas supersede packet-count byte estimation for Prague while ACE remains the fallback and consistency signal when the option or ECEB is absent. Confirming SYN/ACKs carry the initial counters as the path probe when option space permits; retransmitted SYN/ACKs omit the option.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 9768 defines the byte-counter TCP option but not an implementation priority when option space is tight. Always emitting the complete three-field option is the simplest conforming form because truncation is optional; accepting both orders and abbreviations is mandatory for interoperability. Using exact byte deltas only when ECEB is present preserves the existing ACE safety algorithm as the specified no-option fallback without inventing a second wire encoding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 900, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
