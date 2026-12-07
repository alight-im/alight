import DocKit

/// DocKit conversion of `HV-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-033 — VirtualCpu.getRegisters/setRegisters refuse a register set the vCPU backing does not…", path: "tarwin/decisions/hv/hv-033-virtualcpu-getregisters-setregisters-refuse-a-register-set-c34826c8")
enum DecisionHV033VirtualcpuGetregistersSetregistersRefuseARegisterC34826C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `VirtualCpu.getRegisters`/`setRegisters` refuse a register set the vCPU backing does not offer — wrong architecture or unwired slots — with `unsupported feature` before the caller's buffer is validated or pinned, and the backing declares that offer through `RegisterCallContext.offersRegisterSet`, which must agree with its locked transfers. The refusal order is handle errors first, then set availability, then buffer shape.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 names the register-set operations and HV-015 its status codes, but neither orders the refusals. Availability is a property of the vCPU, not of one call's buffer: deciding it after pinning would make the answer depend on the caller's memory rather than the object, and would pin user pages for a call that can never succeed. Agreement between the offer query and the locked transfer keeps the early answer exact rather than a second copy of the backing's wiring.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1583, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
