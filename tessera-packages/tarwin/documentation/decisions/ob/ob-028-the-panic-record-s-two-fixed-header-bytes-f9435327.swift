import DocKit

/// DocKit conversion of `OB-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-028 — The panic record's two fixed-header bytes after the version are the little-endian…", path: "tarwin/decisions/ob/ob-028-the-panic-record-s-two-fixed-header-bytes-f9435327")
enum DecisionOB028ThePanicRecordSTwoFixedF9435327 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic record's two fixed-header bytes after the version are the little-endian online-CPU count (1 through 4,096), and the record checksum covers that count before the TLV payload. Validation requires exactly that many dense register/backtrace CPU pairs before the log and trace tails. This supersedes OB-017's earlier structural validation, which proved dense ordering but not completeness.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 requires registers and backtraces of every CPU. A record containing only a dense prefix can otherwise be internally ordered and correctly checksummed while omitting the remaining CPUs. Encoding the count makes the evidence self-describing across warm reset, covering it by the checksum prevents a two-byte header tear from turning a partial capture into a plausible smaller-machine record, and keeping the count in the fixed header avoids another variable-length prelude on the panic path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 418, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
