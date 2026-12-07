import DocKit

/// DocKit conversion of `LT-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-067 — MessageDecoder.getString() is the borrowing read for a wire-format String: it validates…", path: "tarwin/decisions/lt/lt-067-messagedecoder-getstring-is-the-borrowing-read-for-a-3c291bc5")
enum DecisionLT067MessagedecoderGetstringIsTheBorrowingRead3C291BC5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `MessageDecoder.getString()` is the borrowing read for a wire-format String: it validates UTF-8 without copying and otherwise throws `invalidArgument`. `tessera.system` uses it for `connectService` names written by the client, `listServices` names and required entitlements, and the `volumeChanged` path and `localeChanged` locale in events.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Wire format v1 defines these fields as Strings rather than Bytes, while the no-allocation native API exposes text as raw UTF-8 views. Validation at the boundary keeps a malformed service or system event from handing the caller bytes outside the type; it is deliberately not a service-name, path or BCP-47 policy check because section 12 specifies none. `UserSideTests.serviceDiscoveryRoundTrips` proves Unicode service text is accepted and surrogate bytes are refused in both directions; `systemEventsDecodeByOrdinal` covers valid and malformed event text. The benchmark measures strict service-list decoding at 16 and 1,024 records.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2929, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
