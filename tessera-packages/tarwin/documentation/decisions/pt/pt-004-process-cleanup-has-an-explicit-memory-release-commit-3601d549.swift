import DocKit

/// DocKit conversion of `PT-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PT-004 — Process cleanup has an explicit memory-release commit edge between handle-table drain…", path: "tarwin/decisions/pt/pt-004-process-cleanup-has-an-explicit-memory-release-commit-3601d549")
enum DecisionPT004ProcessCleanupHasAnExplicitMemory3601D549 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process cleanup has an explicit memory-release commit edge between handle-table drain and terminal publication. `commitCleanupMemory` runs only after `beginCleanup`, commits exactly once, leaves every later effect untouched when the memory owner refuses, and is never repeated by a cleanup retry. `finishCleanupAfterMemory` refuses observer publication and job accounting until that edge has committed; the memory owner's closure runs outside the job-tree lock.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §11.5 orders the effects as handle close, memory release, TERMINATED notification and job accounting, while a fail-stop cleanup must resume at the refused effect rather than repeating completed destruction. Without object-owned state for the memory edge, a composition that retried job accounting could either release the address space twice or publish termination before memory release; putting the transition beside the cleanup state makes the ordering exact without giving the object layer ownership of memory-manager internals. Test: `ProcessTests.testStrictCleanupCommitsMemoryOnceBeforeSignalAndAccounting`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 246, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
