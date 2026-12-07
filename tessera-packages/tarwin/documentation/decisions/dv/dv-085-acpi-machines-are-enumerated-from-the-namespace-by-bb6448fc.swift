import DocKit

/// DocKit conversion of `DV-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-085 — ACPI machines are enumerated from the namespace by an AML interpreter in tarwin-device…", path: "tarwin/decisions/dv/dv-085-acpi-machines-are-enumerated-from-the-namespace-by-bb6448fc")
enum DecisionDV085AcpiMachinesAreEnumeratedFromTheBB6448FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI machines are enumerated from the namespace by an AML interpreter in `tarwin-device` (`AcpiInterpreter`): definition blocks (DSDT, SSDTs) are executed directly from their byte code into a namespace of nodes indexed by parent and name segment, `initialize` runs `\_SB._INI` and then each device's `_STA` and `_INI` parent first, and `devices` reports every device, processor and thermal zone whose `_STA` says present or functioning with `_HID`, `_CID`, `_UID`, `_ADR`, decoded `_CRS`, the power states its `_PSx`/`_PRx` objects name, `_PRW`, `_CCA`, a PCI root's `_SEG`/`_BBN` and its parent. A device whose identity or resource objects fail to evaluate is reported marked faulted without resources rather than hidden. Where the ACPI specification and deployed firmware disagree the interpreter follows ACPICA, the reference firmware is tested against: `CreateField` fields read as Buffers, implicit and explicit string conversions use ACPICA's digit formats, a store through an argument holding a reference replaces the named object, an uninitialized local is an error as an operand, `Fatal` is reported to the host which decides whether evaluation continues, and `_OSI` answers from the host with `_OS_` "Tessera" and `_REV` 2. One evaluation runs at a time: `Acquire` never waits, and `Wait` on an unsignaled event sleeps for its timeout or, when the timeout is indefinite, fails. `Load`, `LoadTable`, `Unload`, `DataTableRegion` and SMBus, IPMI and GenericSerialBus regions are refused as unsupported. `PCI_Config` regions resolve their function from the enclosing devices' `_ADR`, the root's `_SEG`/`_BBN` and each intermediate bridge's secondary bus read from configuration space. Turning an `AcpiDevice` into a registry `HardwareDevice` (stable identity, IOMMU group) is platform composition, as for device-tree nodes; `_PRT` is interpreted per DV-090.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.1 requires the kernel to enumerate firmware-described devices from the ACPI namespace and to report identity, resources, power capabilities and parent, but ACPI device objects exist only as the result of executing AML; the specification does not say how. A direct byte-code interpreter needs no second representation of firmware code to keep consistent. ACPICA compatibility is the practical contract because firmware is validated against ACPICA-based systems and several of its behaviours contradict the ACPI text; each one adopted here is fixed by a parity test recorded from ACPICA's `acpiexec` (about 330 methods on 64-bit and 32-bit tables). A single evaluation context makes mutex waits impossible by construction, so refusing an indefinite wait is the only non-deadlocking answer. Dynamic table loading is refused because a table that arrives outside the measured boot chain would extend kernel-interpreted code after boot; serial-bus regions need bus drivers that live in user space (§19) and so cannot be kernel region handlers. Reporting a broken device as faulted keeps the registry honest about hardware that exists without granting resources that could not be verified.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2356, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
