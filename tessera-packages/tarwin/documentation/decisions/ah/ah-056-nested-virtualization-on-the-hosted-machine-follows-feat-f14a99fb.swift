import DocKit

/// DocKit conversion of `AH-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-056 — Nested virtualization on the hosted machine follows FEAT_NV2: the hardware never runs…", path: "tarwin/decisions/ah/ah-056-nested-virtualization-on-the-hosted-machine-follows-feat-f14a99fb")
enum DecisionAH056NestedVirtualizationOnTheHostedMachineF14A99FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Nested virtualization on the hosted machine follows FEAT_NV2: the hardware never runs an inner guest, it lets a guest hypervisor keep its registers in memory and tells the kernel when it enters its guest. `HostedVirtualizationUnit.setNestedVirtualization(_:registerPage:)` turns it on for one guest CPU with a guest physical page (off with nil; refused on a unit made with `nested: false`). While on, reads and writes of system registers `HostedGuestCPU.nestedRegisterBase + n` (`n` below `pageBytes / 8`) are loads and stores of the 8 bytes at `registerPage + 8 * n` through stage two, with no exit unless the page is not mapped, which is an ordinary stage-two fault; the guest instruction `enterGuest` leaves with the exit `nestedEntry`, program counter at the instruction. The kernel runs the inner guest on a `HostedGuestCPU` and space of its own and, to hand an exit to the guest hypervisor, writes the register page, skips `enterGuest` and enters the outer guest again. While off, those registers trap as every system register does and `enterGuest` is an undefined instruction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.6 item 1 says `configuration.nested` exposes virtualization to the guest and lists three hardware mechanisms without choosing a common contract. Trap and redirect is the one all three reduce to with the least hardware state: the kernel's emulation of the guest hypervisor (shadow stage two, exit reflection) is the same code on each, and the register page is what removes the exit per register access that makes nesting unusable without it. A register page in guest memory, reached through stage two, needs no new invalidation or pinning rule: the kernel maps and unmaps it like any guest page.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2064, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
