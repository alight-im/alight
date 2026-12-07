import DocKit

/// DocKit conversion of `MM-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-032 — Device page requests are serviced through one serviceFault composition on the shared…", path: "tarwin/decisions/mm/mm-032-device-page-requests-are-serviced-through-one-servicefault-43c20f5c")
enum DecisionMM032DevicePageRequestsAreServicedThrough43C20F5C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device page requests are serviced through one `serviceFault` composition on the shared virtual addressing table — binding validation, mapping permission and backing restoration — and the dead duplicate binding implementation in the kernel address space file is removed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.12 requires device faults to be serviced like CPU faults with the same permissions; a lookup-only path would publish device translations to unrestored backing, and two parallel binding implementations invite integrators to pick the wrong one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 623, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
