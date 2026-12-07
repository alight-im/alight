import DocKit

/// DocKit conversion of `PW-154` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-154 — KernelPowerDeadlineRouter owns one deep lane's power-service and thermal-poll…", path: "tarwin/decisions/pw/pw-154-kernelpowerdeadlinerouter-owns-one-deep-lane-s-power-6ec0b77f")
enum DecisionPW154KernelpowerdeadlinerouterOwnsOneDeepLaneS6EC0B77F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelPowerDeadlineRouter` owns one deep lane's power-service and thermal-poll registrations and the power half of the split comparator-interrupt protocol. Machine deadline hooks call its owner-specific publication methods; an ordinary hook publishes and replans in one operation, while a hook raised synchronously by the owner drain only republishes. The begin pass's due center root is the dispatch evidence: a service root drains `KernelPowerSpace.service`, a thermal root drains `KernelThermalSpace.pollFirmwareAndApply`, and every other key drains nothing. The lane finish pass remains the only post-drain comparator write.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-153 made the two deadline announcements independent lane sources, but a composition still had to infer which power owner a due root implicated and how to prevent the owner drain's own deadline announcement from programming hardware before the finish pass. Copying that dispatch into compositions risks draining both owners for one interrupt, routing a foreign key into power, or producing repeated and stale comparator writes. One pinned router beside the lane keeps registration lifetime, owner routing and reentrant-publication ordering in the power package without adding a queue or timer state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 83, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
