import DocKit

/// DocKit conversion of `OB-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-086 — DebugStep() is public: finishStep with it takes the architecture's step state out of a…", path: "tarwin/decisions/ob/ob-086-debugstep-is-public-finishstep-with-it-takes-the-0d1f0ee4")
enum DecisionOB086DebugstepIsPublicFinishstepWithIt0D1F0EE4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DebugStep()` is public: `finishStep` with it takes the architecture's step state out of a register set whose step this stub did not arm.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A step trap can arrive for a step the debugger no longer waits for (it detached during the step, or the trap is spurious); the processor must not keep stepping.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 476, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
