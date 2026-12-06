import DocKit

/// DocKit conversion of `UP-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "UP-011 — A soft reboot that fails before PCR 12 is extended aborts with the system running and…", path: "tarwin/decisions/up/up-011-a-soft-reboot-that-fails-before-pcr-12-83a2f961")
enum DecisionUP011ASoftRebootThatFailsBefore83A2F961 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        A soft reboot that fails before PCR 12 is extended aborts with the system running and the slot's tries untouched. Any failure once the extension may have happened, including an uncertain extension, requires a full reboot through firmware.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        After the extension the measurement log names software that is not running (§6.4.3); only a firmware reboot resets the PCRs, and it boots the same armed slot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2097, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
