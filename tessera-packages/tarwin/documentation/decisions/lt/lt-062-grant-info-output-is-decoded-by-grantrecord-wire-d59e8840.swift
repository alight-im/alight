import DocKit

/// DocKit conversion of `LT-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-062 — Grant.info output is decoded by GrantRecord(wire:) as exactly one record and Grant.list…", path: "tarwin/decisions/lt/lt-062-grant-info-output-is-decoded-by-grantrecord-wire-d59e8840")
enum DecisionLT062GrantInfoOutputIsDecodedByD59E8840 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Grant.info` output is decoded by `GrantRecord(wire:)` as exactly one record and `Grant.list` output by `GrantRecordList` in place. Record walking follows `DeviceInfoList`: initialization validates only the vector count's bound, iteration validates and decodes each variable record once as it is reached, reaching the end validates exact length, and `scopeDisplay` borrows the caller's output buffer. The record keeps `rights` as the append-only raw option set; malformed node-kind, lifetime or state enumerants, malformed UTF-8, a presence word other than 0 or 1, truncation and trailing bytes are rejected.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.2 gives `GrantRecord` in section 10.3 encoding but does not name the no-allocation Swift decoding surface. One throwing record view and one sequential borrowing walk decode no bytes the caller did not consume, copy nothing and stay linear in the records walked; the `GrantRecord vector parse` benchmark measures 16 and 1024 records. `GrantRecordWireTests` uses an independent encoder to cover present and absent expiries, every scalar field, exact one-record input, empty vectors, every truncation boundary, malformed enumerants, UTF-8, optional presence, lying counts and trailing bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2844, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
