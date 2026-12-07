import DocKit

/// DocKit conversion of `EX-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-107 — The composition ping client owns one fixed echo identifier and disambiguates by…", path: "tarwin/decisions/ex/ex-107-the-composition-ping-client-owns-one-fixed-echo-b1914c65")
enum DecisionEX107TheCompositionPingClientOwnsOneB1914C65 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The composition ping client owns one fixed echo identifier and disambiguates by sequence; replies matching nothing are silently dropped, and outstanding requests expire after three seconds. Composition authorizes source and destination explicitly — the pump never invents a source address.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 requires the echo service and LibTessera §15 has no ping surface, so ping is composition-internal service machinery rather than endpoint API. The fixed identifier is sufficient because matching is against the pump's own outstanding registry, never against foreign traffic; the three-second bound keeps the registry finite under total loss, and silent drops of unmatched replies are required since any host may answer a ping we no longer track.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 897, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
