import DocKit

/// DocKit conversion of `LD-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-045 — Expose late-loaded TLS reservation as a cause-carrying result: structurally valid…", path: "tarwin/decisions/ld/ld-045-expose-late-loaded-tls-reservation-as-a-cause-19ce3518")
enum DecisionLD045ExposeLateLoadedTlsReservationAs19CE3518 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Expose late-loaded TLS reservation as a cause-carrying result: structurally valid PT_TLS evidence that cannot fit the reserved 64 KiB surplus is `tlsExhausted`, the `TVISA-RT-0003` admission cause, while malformed template evidence and missing surplus sequencing remain invalid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §19.2 assigns `TVISA-RT-0003` only when a late-loaded image does not fit the static TLS surplus; an optional reservation result collapses that runtime refusal into malformed evidence and prevents exact admission reporting.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1025, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
