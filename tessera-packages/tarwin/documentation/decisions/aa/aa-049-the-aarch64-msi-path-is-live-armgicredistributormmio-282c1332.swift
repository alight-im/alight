import DocKit

/// DocKit conversion of `AA-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-049 — The aarch64 MSI path is live.", path: "tarwin/decisions/aa/aa-049-the-aarch64-msi-path-is-live-armgicredistributormmio-282c1332")
enum DecisionAA049TheAarch64MsiPathIsLive282C1332 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 MSI path is live. `ArmGICRedistributorMMIO.enableLPIs(propertiesBase:pendingBase:)` installs a redistributor's LPI tables and sets GICR_CTLR.EnableLPIs; it refuses a redistributor that already has LPIs on and returns true only when the table addresses, the identifier width and the enable bit read back. `ArmGICITSCommandQueue` is the live ITS command queue: `submit` appends one command at GITS_CWRITER when the queue has room and the ITS reports no stall, cleans the entry to the point of coherency and advances the tail; `isDrained` is one read that tells drained, working and stalled apart, so the wait and its bound stay with the caller, who holds the ITS command lock. `ArmGICGroup1InterruptIO.finish` writes ICC_DIR_EL1 only for SGIs, PPIs and SPIs. `tests/LPIProbe/run.sh` programs QEMU's ITS and one redistributor with these, maps two events of one device to two LPIs and raises them with the ITS INT command: each arrives as its own LPI; one raised inside a kcore interrupt-masking critical section is recorded in the pending table and delivered at unlock; one disabled in the property table (INV) stays pending until enabled; CLEAR takes a pending one back; after MAPD with V = 0 and a new mapping over a zeroed table the event is dropped until mapped anew.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.1 makes LPIs through the ITS the MSI mechanism on aarch64; the package had the register and command encodings and nothing that ran them against an interrupt controller. The tables cannot be changed while LPIs are enabled (the architecture makes that UNPREDICTABLE), so a second enable is a refusal, not a rewrite. The queue never overwrites an entry the ITS has not read and never hides a stall, because a silently lost MAPTI is a device whose interrupts go nowhere. An LPI has no active state, so its priority drop is its completion and a deactivation write names nothing. INT takes the same translation as a device's write to GITS_TRANSLATER, which a CPU cannot make with a device's identity; a device raising its own MSI is evidence the device packages owe. The probe zeroes the interrupt translation table before mapping the device again because the ITS takes a table as it finds it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2374, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
