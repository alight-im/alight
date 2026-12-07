import DocKit

/// DocKit conversion of `PW-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-034 — Wake-lock timeouts are a per-kind policy fixed at composition: a scope (system or one…", path: "tarwin/decisions/pw/pw-034-wake-lock-timeouts-are-a-per-kind-policy-5928f78f")
enum DecisionPW034WakeLockTimeoutsAreAPer5928F78F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wake-lock timeouts are a per-kind policy fixed at composition: a scope (system or one subsystem), a default applied to a zero timeout and a maximum applied to every timeout, each with zero meaning none. A policy whose Cpu kind has no default is refused, and a maximum requires a default no larger than it. The deadline is the Boot time of the call plus the granted timeout, saturating at the end of Boot time.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §18.2 says the timeout caps the lock, zero means the system default and Cpu is never unlimited, without giving values. The values are the power service's to choose; making an unlimited Cpu policy unrepresentable keeps the rule from depending on that choice.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1818, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
