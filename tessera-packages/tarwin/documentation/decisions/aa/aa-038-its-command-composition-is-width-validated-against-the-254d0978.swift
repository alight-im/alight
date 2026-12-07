import DocKit

/// DocKit conversion of `AA-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-038 — ITS command composition is width-validated against the exact machine before bytes…", path: "tarwin/decisions/aa/aa-038-its-command-composition-is-width-validated-against-the-254d0978")
enum DecisionAA038ItsCommandCompositionIsWidthValidated254D0978 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ITS command composition is width-validated against the exact machine before bytes exist: `ArmGICITSCapabilities` carries the GITS_TYPER device/event/collection widths and PTA form, collection width applies the architectural CIL rule (16 bits when CIL is set, CIDbits+1 otherwise), an ITS without physical-LPI support is rejected outright, and MAPC/SYNC accept only the target form the machine speaks — physical redistributor bases in command bits [51:16] for PTA=1, GICR_TYPER processor numbers in bits [31:16] for PTA=0. MOVALL is emitted only for a PTA=1 machine because the command is architecturally undefined otherwise. Command-queue offsets are whole-command byte distances in register bits [19:5]; ring free space reserves exactly one entry because writer-equals-reader is architecturally empty. Table layout is always derived from GITS_BASER read-back, including the 64 KiB-page form where register bits [15:12] carry physical bits [51:48]; for 4/16 KiB pages nothing above bit 47 is ever an address bit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.1 makes GICv3-with-ITS LPIs the MSI mechanism and section 18.2 requires per-DeviceSlot vectors routed to driver CPUs, but the specification does not state the software encoding boundary. The raw encoders already in the architecture package are byte-exact and width-agnostic; without a machine-width gate a device, event or collection the silicon cannot represent would silently truncate onto another device's translation. INV deliberately carries no collection — the architecture resolves it from the mapping itself — so invalidation cannot be misdirected by a retarget in flight. Deriving table geometry only from read-back matches the architectural rule that implementations may round entry sizes up.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1505, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
