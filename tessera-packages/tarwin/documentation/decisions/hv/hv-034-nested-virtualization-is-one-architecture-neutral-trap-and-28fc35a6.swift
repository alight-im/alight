import DocKit

/// DocKit conversion of `HV-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-034 — Nested virtualization is one architecture-neutral trap-and-redirect contract in tarwin-hv/nested.", path: "tarwin/decisions/hv/hv-034-nested-virtualization-is-one-architecture-neutral-trap-and-28fc35a6")
enum DecisionHV034NestedVirtualizationIsOneArchitectureNeutral28FC35A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Nested virtualization is one architecture-neutral trap-and-redirect contract in `tarwin-hv/nested`. A guest hypervisor's inner vCPU state is a 4/16 KiB register page of little-endian slots: control/format, interception mask, TVISA program/interrupt/counter state, translation mode and stage-one description, four list registers, 31 general registers and a four-word exit record. Slot zero is format version one with the outer architecture encoded; malformed control is validated as a whole and never forms a partial inner CPU. System registers `0x8000_0000 + n` are exactly the memory words of that page, so their faults are ordinary stage-two memory faults. `enterGuest` exits at its own instruction; the kernel validates the page, runs the inner TVISA vCPU through direct or stage-one translation, writes state and exit record back in one writeback, and either reports the exit to the outer VMM or reflects it to the guest hypervisor. Outer interception always wins; cancellation, host interrupts and budget are outer run-control events and are never reflected. A reflected exit skips `enterGuest`, because the guest hypervisor consumes the register-page exit record as the instruction's result. Stage-one configuration packing is fixed: virtual width/level count and physical width in the low bytes, then the architecture's update, write, execute and privilege feature bits, with aarch64's granule shift in bits 21...28.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.6 exposes nested virtualization through three unlike hardware mechanisms but does not choose the software contract shared by them. The register page is the common reduction already chosen for hosted hardware (AH-056): it removes one exit per guest-hypervisor register access without inventing a second hardware state object. Exact TVISA behavior is required because a nested guest must observe the same instruction, memory-fault, interrupt and program-counter rules as the machine it is nested under; reflection precedence follows the universal rule that the outer hypervisor's intercept is authoritative, while run-control events are not architectural activity of the inner guest. A whole validated control image prevents a half-formed vCPU from becoming observable, and output exit fields mirror the VMCS/VMCB fact that state and exit information belong to the hypervisor when control returns.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3066, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
