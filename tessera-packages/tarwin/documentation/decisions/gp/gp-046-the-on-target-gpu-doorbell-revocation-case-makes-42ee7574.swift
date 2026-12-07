import DocKit

/// DocKit conversion of `GP-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-046 — The on-target gpu.doorbell-revocation case makes the conformance guest the hosting…", path: "tarwin/decisions/gp/gp-046-the-on-target-gpu-doorbell-revocation-case-makes-42ee7574")
enum DecisionGP046TheOnTargetGpuDoorbellRevocation42EE7574 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The on-target `gpu.doorbell-revocation` case makes the conformance guest the hosting machine of its own kernel and client: at EL2 it installs a stage-2 translation that leaves the device's doorbell page unbacked, runs a kernel regime at EL1 whose stage-1 tables are the client's address space and a client at EL0, and gives every stage-2 abort on the page to `TvGpuDoorbellPage`. A load, a refused store or a fetch the device model faults is delivered to the kernel as a synchronous external abort on the access; an accepted store resumes the client after the instruction. The backing input of `DoorbellEnforcement.decide` is the negotiated `trappedDoorbell` bit, the translation input is derived from the leaf `armUserPageCached` makes for writable, non-executable device memory, and the grant record is `DoorbellMappings`, whose `revoke` clears the leaf, invalidates the world's translations and stops the device's page. The case exists on aarch64 only, and `TARWIN_GUEST_ARCHS` selects the machines a guest plan runs on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires doorbell attributes and revocation in the GPU suite, and GP-044 makes a trapping device model the only way a page is write-only, so evidence needs something beneath the kernel; tvmm does not host the page yet and the image is the only code on the machine. The image boots at EL2 on the aarch64 board, at S-mode without the hypervisor extension on the rv64 board and with a processor model that depends on the host on the x64 board, so only aarch64 can host a world without changing the boards every other guest case runs on. The specifications do not say how a device model's fault reaches the guest kernel; an external abort is what the architecture gives a bus that refuses an access and is distinct from every fault the kernel's own translation raises, which is what lets the case tell the device's refusal from the unmapped page after revocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2430, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
