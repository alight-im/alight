import DocKit

/// DocKit conversion of `PW-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-004 — Connected-standby support is a boot/platform capability supplied to the power composer.", path: "tarwin/decisions/pw/pw-004-connected-standby-support-is-a-boot-platform-capability-bf7c006d")
enum DecisionPW004ConnectedStandbySupportIsABootBF7C006D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Connected-standby support is a boot/platform capability supplied to the power composer. Admitting `connectedStandby` without it is unsupported rather than a fallback to suspend-to-idle; `suspendToIdle` remains the only sleep mode on non-mobile hardware, and no hibernation mode exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.1 scopes connected standby to mobile devices but does not say how the kernel learns the form factor. A trusted platform capability is the narrowest composition input; silently substituting another state would misrepresent wake behavior to the power service.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1098, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
