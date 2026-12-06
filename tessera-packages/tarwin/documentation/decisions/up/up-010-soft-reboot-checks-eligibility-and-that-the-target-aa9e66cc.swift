import DocKit

/// DocKit conversion of `UP-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "UP-010 — Soft reboot checks eligibility and that the target slot is armed before any application is told to terminate.", path: "tarwin/decisions/up/up-010-soft-reboot-checks-eligibility-and-that-the-target-aa9e66cc")
enum DecisionUP010SoftRebootChecksEligibilityAndThatAA9E66CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        Soft reboot checks eligibility and that the target slot is armed before any application is told to terminate. The termination deadline is the caller's nonzero budget from the moment of delivery; the reboot proceeds when every application has acknowledged or exited, or at the deadline.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        §29.3 step 1 gives applications a deadline but no value; the lifecycle policy owns the value, and applications must not be terminated for a reboot that cannot happen.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2096, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
