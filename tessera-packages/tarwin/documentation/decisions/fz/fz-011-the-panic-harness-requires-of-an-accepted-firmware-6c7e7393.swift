import DocKit

/// DocKit conversion of `FZ-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-011 — The panic harness requires of an accepted firmware watchdog table that the kernel then…", path: "tarwin/decisions/fz/fz-011-the-panic-harness-requires-of-an-accepted-firmware-6c7e7393")
enum DecisionFZ011ThePanicHarnessRequiresOfAn6C7E7393 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic harness requires of an accepted firmware watchdog table that the kernel then touches only registers the table names, with the named width, keeps every write inside the instruction's field (other bits zero, or as read when the instruction preserves), and programs a countdown that lasts at least the timeout asked. The countdown property is required only where the table's count field can hold every count of the range its header declares; a narrower or non-contiguous field is reported as the class `watchdog:count-field-narrower-than-range`, not as a failure. In the panic sequence the harness requires one record under the first cause, written after the stop request and before any reset, by the owning CPU only, with bounded waits under a stopped or backward clock, and that no other CPU's status changes after the record; whether a second failure before the owner's own capture leaves the owner's registers out of the record is reported as a class only. Recovery follows the package's reading that a device with no credential enrolled may be erased. A defect found in a package the harness does not own is listed in the fuzz README and marked a known issue in that target's test; it is not removed from the oracle.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 30 states what a panic, the watchdog and recovery achieve, not how a contradictory firmware table or a failure inside the panic path is handled, so the harness fixes only the properties that follow from "a kernel that stops scheduling is reset", "stops other CPUs, writes the panic record, and reboots" and "after confirming the user's credential". Keeping a found defect in the oracle keeps the health capture honest while the owning package is fixed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2413, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
