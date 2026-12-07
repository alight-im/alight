import DocKit

/// DocKit conversion of `TH-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TH-003 — The producer wire encoding of thermalChanged is one 32-byte wire-format-v1 message: the…", path: "tarwin/decisions/th/th-003-the-producer-wire-encoding-of-thermalchanged-is-one-082509b5")
enum DecisionTH003TheProducerWireEncodingOfThermalchanged082509B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The producer wire encoding of `thermalChanged` is one 32-byte wire-format-v1 message: the 24-byte header with transaction zero, the FNV-1a ordinal of `tessera.system/thermalChanged`, the EVENT flag and protocol version 2026.10, then the UInt32 level at offset 24 and zero padding to the eight-byte boundary. Levels above 3 and short output storage produce no partial bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §12 already defines the event and wire-format v1 defines fixed-field alignment and message padding, but no producer-side constant existed outside the client decoder. Encoding through the same contract and proving it against the independent `SystemEvent` decoder removes a second interpretation of the ordinal, flags, version and padding; refusing malformed input before touching storage prevents a partial event from being interpreted as a valid thermal state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3045, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
