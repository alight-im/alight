import DocKit

/// DocKit conversion of `PD-131` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-131 — Driver-side AML events and mutexes are stateful namespace objects.", path: "tarwin/decisions/pd/pd-131-driver-side-aml-events-and-mutexes-are-stateful-b75eacff")
enum DecisionPD131DriverSideAmlEventsAndMutexesB75EACFF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driver-side AML events and mutexes are stateful namespace objects. `Signal` saturating-counts pending event wakeups, `Reset` clears them, and `Wait` consumes one; an unsignaled finite `Wait` necessarily times out after real host time, while timeout `0xffff` is `AMLError.wouldBlock` because no concurrent AML thread exists inside one evaluation. Mutexes are recursive for the one interpreter thread, enforce ACPI sync-level ordering even for recursive acquisition, preserve the original level when same-level mutexes are released out of order, and are force-released only when the public table load or evaluation leaves the interpreter, not when a nested method returns. Unbalanced or wrongly ordered release is `AMLError.mutex`. Objects passed by reference through locals or arguments are the same synchronization objects as their direct paths.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ACPI defines events as counting objects and mutexes as recursive, ordered objects; ACPICA also force-releases a thread's mutexes when the thread leaves the interpreter while deliberately allowing one method to acquire and another to release beneath one parent evaluation. The previous driver-side interpreter consumed `Signal`, `Reset`, `Release`, `Acquire` and `Wait` without state, so firmware observations were independent of what it had signaled or acquired. Modeling one interpreter entry as one AML thread matches the interpreter's serialized evaluation design without inventing a peer that could wake an infinite wait. Tests `InterpreterTests.testEventsCountSignalsAndWaitsFailClosed`, `testMutexesCountAcquisitionAndRefuseUnbalancedRelease`, and `testMutexSyncLevelsOrderAndInterpreterExitReleases`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2836, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
