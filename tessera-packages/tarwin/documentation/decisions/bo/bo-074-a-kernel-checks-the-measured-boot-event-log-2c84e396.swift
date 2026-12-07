import DocKit

/// DocKit conversion of `BO-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-074 — A kernel checks the measured-boot event log it is handed against the boot set it is…", path: "tarwin/decisions/bo/bo-074-a-kernel-checks-the-measured-boot-event-log-2c84e396")
enum DecisionBO074AKernelChecksTheMeasuredBoot2C84E396 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A kernel checks the measured-boot event log it is handed against the boot set it is handed: `eventLogRecordsBootSet` accepts a log only when it walks to its end and holds exactly one "Tarwin boot set" event, on PCR 8 and extended, whose SHA-256 digest is that of the boot set bytes in memory, followed by exactly one "Tarwin boot configuration" event on PCR 9. The boot-test kernel of the QEMU boot runs fails the boot when it does not hold. The configuration digest is not compared, because the block does not carry the configuration bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.4 has tarboot measure the boot set into PCR 8 and its configuration into PCR 9, and section 6.6 hands the kernel the event log; nothing on a machine tied the two together, so a loader that measured other bytes than the ones it started would have passed every run. The check reads no TPM, so it shows the log is about this boot set, not that the registers match the log.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1761, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
