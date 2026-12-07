import DocKit

/// DocKit conversion of `PW-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-016 — The portable suspend composer orders platform entry as secondary-CPU park…", path: "tarwin/decisions/pw/pw-016-the-portable-suspend-composer-orders-platform-entry-as-f4ddd08f")
enum DecisionPW016ThePortableSuspendComposerOrdersPlatformF4DDD08F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The portable suspend composer orders platform entry as secondary-CPU park, memory-controller self-refresh preparation, then boot-CPU deepest idle; the return order is boot-CPU resume, memory-controller completion, secondary-CPU resume, then reverse-order device resume. The deepest-idle primitive owns the exact hardware instant at which memory enters self-refresh and must provide that evidence for the idle interval. Secondary-park and memory-preparation refusals are pre-effect refusals; memory completion and secondary-CPU resume after successful preparation are mandatory infallible platform operations at this boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.1 requires deepest CPU idle and memory self-refresh but does not specify the SMP ordering or which hardware/firmware actor moves memory. Parking secondary CPUs before memory preparation prevents concurrent memory traffic from defeating self-refresh, while making preparation/completion the portable boundary avoids pretending the executing boot CPU can always perform the physical exit before it has memory access again. Restoring the memory controller before secondary CPUs or devices preserves the reverse dependency order and keeps every rollback pre-effect until the boot CPU actually parks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1110, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
