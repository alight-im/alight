import DocKit

/// DocKit conversion of `TS-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-061 — Architectural-counter conversion uses the full UInt64 nanosecond clock domain.", path: "tarwin/decisions/ts/ts-061-architectural-counter-conversion-uses-the-full-uint64-36231f11")
enum DecisionTS061ArchitecturalCounterConversionUsesTheFull36231F11 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Architectural-counter conversion uses the full UInt64 nanosecond clock domain. Conversion fails only when the exact nanosecond result or its composition with sleep/UTC state would overflow UInt64; no fixed uptime ceiling is imposed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 defines unbounded time since boot and consumed CPU time but not an artificial several-day representable limit. Splitting whole seconds from the fractional counter remainder preserves exact floor semantics at high frequencies without a widening division primitive, while fail-closed overflow keeps clocks from wrapping.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1189, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
