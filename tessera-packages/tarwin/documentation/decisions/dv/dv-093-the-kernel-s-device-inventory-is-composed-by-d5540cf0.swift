import DocKit

/// DocKit conversion of `DV-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "DV-093 — The kernel's device inventory is composed by enumerateMachine (TarwinFirmware) into the…", path: "tarwin/decisions/dv/dv-093-the-kernel-s-device-inventory-is-composed-by-d5540cf0")
enum DecisionDV093TheKernelSDeviceInventoryIsD5540CF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's device inventory is composed by `enumerateMachine` (`TarwinFirmware`) into the parent-first snapshot the registry stages. (1) Every function found by the ECAM walk is probed: memory BARs are sized with memory and I/O decode off and every register restored; a BAR firmware left at zero, an I/O BAR and a BAR outside its host bridge's forwarded windows is not an aperture, and a window's translation is added to give the processor address. (2) ACS is switched on at every function that has it (source validation, translation blocking, request redirect, completion redirect, upstream forwarding, as far as implemented) and read back; groups are formed from what the hardware kept. A function shares a group with the bridge above it unless every bridge from the root down isolates: a root or downstream port isolates when it has an ACS capability and enforces every one of source validation, request redirect, completion redirect and upstream forwarding that it implements; an upstream port isolates when it is alone in its slot or enforces the function controls; a conventional bridge and a PCI Express-to-PCI bridge never do. Functions of one multi-function slot share a group unless each enforces request redirect, completion redirect and upstream forwarding as far as implemented; a port function counts by the port rule. Requester pairs the IOMMU owner names as aliases are joined. A PCI group's number is `1 << 56 | segment << 16 | lowest requester`; a firmware device has a group of its own, `2 << 56 |` the low 56 bits of its stable identifier, or `3 << 56 | n` for devices the IOMMU owner marks as sharing stream `n`. (3) Kernel-owned devices (host bridges, interrupt controllers) and devices whose firmware description failed are listed with no group, apertures or interrupts, so they can never have a slot. (4) An aperture that overlaps another device's, a kernel-owned device's or a range the kernel reserves is withheld from every claimant and reported. (5) An ACPI object with `_ADR` directly under a host bridge, or under the object of a PCI-to-PCI bridge, is the companion of that PCI function: it is not a device of its own, it adds its power states and wake ability to the function, and an object for a slot nothing answers in is dropped with everything it encloses. (6) A function's wired interrupt is its pin looked up in the routing of the nearest bus owner above it that has one, rotated `(pin + device) mod 4` at each bridge without one; a pin firmware does not describe is no interrupt. (7) Stable identifiers come from the identity owner through DV-056's derivation; enumeration supplies the canonical bus path: a firmware device's exact firmware path (DV-058 for device trees, the namespace path for ACPI), and for a PCI function `"PCI" 00 || segment u16le || root bus || (device << 3 | function)` for each hop from the root bus to the function. A missing, zero or repeated identifier fails the enumeration. (8) A firmware device's 64-bit identity is its `_HID` or first `compatible` string packed first byte lowest when at most eight bytes, else its FNV-1a 64 digest; a PCI function's is `subsystem << 32 | device << 16 | vendor`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.1 requires the kernel to enumerate firmware devices and PCIe hierarchies into a registry holding identity, resources, power capabilities, IOMMU group and parent, and section 19.2 gives a slot one device "or one IOMMU group, when the hardware cannot isolate its members", but neither says how groups are decided, how resources firmware describes twice are treated, or what position evidence a PCI function has. The grouping rules are the conservative reading of PCI Express ACS: two functions are apart only when hardware that was asked to redirect their peer-to-peer traffic through the root confirms it does; reading the control back means a port that advertises a control and ignores the write is not trusted. Requiring only implemented controls follows the ACS rule that a control a component cannot violate need not be implemented, but a port with no ACS capability at all gives no evidence. Withholding a contested aperture from all claimants is the only choice that never hands one driver another's registers. Bus numbers below the root change when firmware or a hot-plug renumbers, so they cannot be position; the path of device/function hops is what stays the same for "the same device in the same position" (DeviceKit.md section 5.1). Deriving a firmware device's group from its stable identifier keeps the number the same across re-enumeration without a table of issued numbers; two devices landing on one 56-bit value is refused instead of merged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2403, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
