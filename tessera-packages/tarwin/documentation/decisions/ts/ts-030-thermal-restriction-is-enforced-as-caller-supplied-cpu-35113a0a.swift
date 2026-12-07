import DocKit

/// DocKit conversion of `TS-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-030 — Thermal restriction is enforced as caller-supplied CPU-time caps for Background…", path: "tarwin/decisions/ts/ts-030-thermal-restriction-is-enforced-as-caller-supplied-cpu-35113a0a")
enum DecisionTS030ThermalRestrictionIsEnforcedAsCaller35113A0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Thermal restriction is enforced as caller-supplied CPU-time caps for Background, Utility and UserInitiated in fixed windows, using each thread's effective class. A nil or one-full-CPU cap is unrestricted, zero fully restricts the class, installing a policy starts a fresh window, and UserInteractive/Deadline caps cannot be represented.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.1 and 26.4 require restriction and then capping but give neither the mechanism nor numeric thermal-state mapping. Per-CPU bandwidth windows directly bound heat even for a lone thread, effective-class enforcement protects donated interactive and realtime work as the spec requires, and the platform thermal composer owns the unspecified policy values.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 671, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
