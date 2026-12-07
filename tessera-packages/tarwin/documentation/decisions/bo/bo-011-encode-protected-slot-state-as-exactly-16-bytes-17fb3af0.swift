import DocKit

/// DocKit conversion of `BO-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-011 — Encode protected slot state as exactly 16 bytes: ASCII TSLT, revision 1, active slot…", path: "tarwin/decisions/bo/bo-011-encode-protected-slot-state-as-exactly-16-bytes-17fb3af0")
enum DecisionBO011EncodeProtectedSlotStateAsExactly17FB3AF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Encode protected slot state as exactly 16 bytes: ASCII `TSLT`, revision 1, active slot, per-slot tries and a one-bit success flag, the one-bit persistent recovery request of BO-036, one zero byte, and a little-endian CRC-32 (IEEE reflected) of the first 12 bytes. The carrying firmware/SoC store must authenticate and atomically persist it; CRC only rejects torn or corrupted bytes, and malformed state selects recovery rather than zero tries.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.5 does not define the protected variable encoding. A fixed little-endian binary format is implementable in the no-allocation boot profile (unlike Foundation-dependent codecs), exact measurement-independent state stays small, and whole-object validation prevents a partial or truncated state from being interpreted as boot authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 272, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
