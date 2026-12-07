import DocKit

/// DocKit conversion of `AA-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-064 — The aarch64 package reads what firmware says about the machine's interrupts into one…", path: "tarwin/decisions/aa/aa-064-the-aarch64-package-reads-what-firmware-says-about-278272f9")
enum DecisionAA064TheAarch64PackageReadsWhatFirmware278272F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 package reads what firmware says about the machine's interrupts into one description, `ArmFirmwareInterrupts` (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/FirmwareInterrupts.swift`), from either source of section 5.2: `armFirmwareInterrupts(madt:gtdt:)` for ACPI and `armFirmwareInterrupts(deviceTree:)` for a flattened device tree. It holds the GICv3 (distributor base, up to 16 redistributor regions, up to 16 translation services with firmware's identifier, the shared maintenance interrupt), the five generic timers' interrupts with trigger, polarity and whether they keep counting in idle, and the first watchdog the non-secure world owns (the two frames `ArmGenericWatchdog` drives and its interrupt). From ACPI: one GIC distributor structure of version 3, 4 or unstated (0, left to `GICD_PIDR2`); the redistributor discovery ranges, or without any the base each enabled or online-capable processor's structure names (`redistributorsPerProcessor`), read with the per-processor performance, maintenance and profiling interrupts and efficiency class through the single-pass walk `ArmMADTProcessors`; a GSIV is the INTID. From a tree: the enabled `arm,gic-v3` node at any depth to eight, `#redistributor-regions` regions after the distributor in `reg`, its `arm,gic-v3-its` children numbered in tree order, `arm,armv8-timer` in the binding's order or by `interrupt-names`, and `arm,sbsa-gwdt`; every `reg` is translated through the `ranges` of each bus above it, and the timer's, watchdog's and controller's `interrupts` are read as specifiers of that controller. Refused, never guessed: a bad signature, length or checksum, a structure running past its table, a second distributor or a GICv1/v2 (`unsupportedController`), a bus without `ranges`, a timer or performance interrupt that is not a PPI, a watchdog interrupt that is not an SPI, a missing EL1 physical or virtual timer, more regions or services than the description holds. Nothing is mapped or written. The linked kernel does not call it yet: `tessera/build/tarwin-kernel` still walks the tree itself for a controller one level below the root and takes INTID 26 for its timer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 requires ACPI on UEFI systems and a device tree otherwise, and section 18.1 a GICv3 with ITS, but the spec does not say where the kernel learns the controller's addresses or the timer interrupts; until now no kernel source read a GIC from an MADT or a timer from a GTDT, so an aarch64 machine described by ACPI could not take an interrupt, and the composition's tree walk fit QEMU's layout only. One description for both sources keeps everything above it independent of the firmware. Lookups by interrupt parent phandle, GICv2m frames and memory-mapped timer blocks are left out: a machine Tarwin admits has one GICv3, which is the interrupt parent of these nodes, takes MSIs through the ITS and uses the system-register timers. The fixed capacities keep the reader free of allocation before the kernel heap exists; a table exceeding them is refused rather than truncated.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2630, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
