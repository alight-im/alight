import DocKit

/// DocKit conversion of `QE-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-012 — The end-to-end harness does not compile the composed kernel's stage numbers into…", path: "tarwin/decisions/qe/qe-012-the-end-to-end-harness-does-not-compile-5026f1b7")
enum DecisionQE012TheEndToEndHarnessDoes5026F1B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The end-to-end harness does not compile the composed kernel's stage numbers into itself: it reads the `case` lines of `enum BootStage` in the composition's `BootRecord.swift` and matches the stages it knows by name. A number the kernel publishes under a name the harness does not know, or no name, is `kernel-stage-unknown`, never the next known stage. The composition's last stage is `processors` (after `heap`), and a probe is credited only with its own observation: preemption by the published `preempted` stage, a panic by its fault plus the recovered record, observation additionally by log entries ending in the cause and both trace classes in the record tails, and the guard probe by the guard-page write faulting and the record surviving reset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6 does not fix the kernel's internal bootstrap-stage numbering, which changes as the composition gains stages; hard-coding it made a later stage look like an earlier one or like success. The probe observations are the smallest evidence that distinguish the mechanism being validated from a kernel that merely reached the same bootstrap stage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2318, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
