import DocKit

/// DocKit conversion of `VM-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-055 — Section 24.2 says guest RAM is \"memory objects mapped into the VM\" and gives no guest-physical layout.", path: "tarwin/decisions/vm/vm-055-section-24-2-says-guest-ram-is-memory-7cb0b0ba")
enum DecisionVM055Section242SaysGuestRam7CB0B0BA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.2 says guest RAM is "memory objects mapped into the VM" and gives no guest-physical layout. On the KVM-hosted x64 machine, RAM that would reach the device window (0xE000_0000 to 4 GiB: PCI configuration space, device memory, the interrupt controllers) continues at 4 GiB. `GuestAperture` carries the window as a gap: `size` is the RAM, `extents` its two parts, and a span is in the aperture only when none of it is in the gap and it does not pass over it. The RAM stays one memory object of `size` bytes, mapped twice (the part above the gap directly follows the part below); snapshot page numbers and dirty bits are offsets into that object, so the snapshot format and snapshots of smaller machines are unchanged. Everything the VMM places at boot (kernel, initrd, tables, the entry identity map, the Tessera boot set) is in the part below the gap. The limit is 1 TiB less the window.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The interrupt controllers and the 32-bit PCI window are at fixed addresses below 4 GiB, so RAM has to go around them, as on every x64 machine. Every device model already admits guest addresses through one aperture check, so making that check know the gap refuses buffers in or across the window everywhere at once, where a second RAM type would have needed each model changed and could have missed one. One memory object keeps ballooning, discard and snapshots working on offsets with no per-part state. Safest first: placing boot data below the gap keeps it reachable by 32-bit fields of the Linux boot protocol.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1920, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
