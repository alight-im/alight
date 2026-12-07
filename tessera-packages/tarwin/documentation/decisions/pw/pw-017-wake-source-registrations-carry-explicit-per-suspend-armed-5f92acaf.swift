import DocKit

/// DocKit conversion of `PW-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-017 — Wake-source registrations carry explicit per-suspend armed state. armForSleep rolls…", path: "tarwin/decisions/pw/pw-017-wake-source-registrations-carry-explicit-per-suspend-armed-5f92acaf")
enum DecisionPW017WakeSourceRegistrationsCarryExplicitPer5F92ACAF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wake-source registrations carry explicit per-suspend armed state. `armForSleep` rolls platform arming failures back in reverse registration order using caller-pinned scratch; `disarmForSleep` retries only sources whose platform disarm has not yet succeeded. Explicit unregister or reconfiguration of an armed source is refused until resume, while mandatory process teardown is deferred and completed by successful disarm.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 requires configured interrupts, timers and network patterns to wake the machine but does not specify registration lifetime during the suspend transition. Treating arming as ordinary registration state would let process teardown remove the very validator needed when that wake fires; explicit armed state preserves the configured wake contract without making teardown or recovery scan fixed capacity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1111, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
