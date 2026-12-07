import DocKit

/// DocKit conversion of `TA-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-005 — A terminal job standing is both policy and a death claimant: the bounded standing drain…", path: "tarwin/decisions/ta/ta-005-a-terminal-job-standing-is-both-policy-and-d7e0af76")
enum DecisionTA005ATerminalJobStandingIsBothD7E0AF76 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A terminal job standing is both policy and a death claimant: the bounded standing drain publishes a scheduler/I/O policy whose `terminating` bit is the exact `.terminate` gate, then asks the task space to terminate the still-live generation as `.jobKilled`. The task space's first-cause rule decides whether that claimant wins; a concurrent exit, direct kill, crash or jetsam already published keeps its attribution. The policy publication happens before accepting termination because teardown can release the process object's kernel reference synchronously, and TA-004's later removal publication remains the exact edge that erases the level-state projection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.1 makes a killed job condemn its members, while §11.5 requires one exact death cause. Job-kick delivery is a collapsed level-state signal, so attributing death inside the any-context kick would take the task and job locks in the wrong nesting and can duplicate work; the single bounded lifecycle worker rereads the current standing and is the serialization point. Making the terminal bit explicit prevents scheduler and I/O consumers from treating a condemned process as ordinary runnable level state during the bounded interval before death publication drains. Test: `LifecyclePolicyProjectionTests.testTerminalJobStandingProjectsAsTerminating`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3106, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
