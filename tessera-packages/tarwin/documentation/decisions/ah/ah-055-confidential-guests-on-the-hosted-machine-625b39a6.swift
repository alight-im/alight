import DocKit

/// DocKit conversion of `AH-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-055 — Confidential guests on the hosted machine (ConfidentialGuests.swift) have the shape Arm…", path: "tarwin/decisions/ah/ah-055-confidential-guests-on-the-hosted-machine-625b39a6")
enum DecisionAH055ConfidentialGuestsOnTheHostedMachine625B39A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Confidential guests on the hosted machine (`ConfidentialGuests.swift`) have the shape Arm CCA realms, SEV-SNP and TDX share. `HostedVirtualizationUnit.makeConfidentialGuest` makes one (nil on a unit made with `confidential: false`, or when the host gives no entropy for the platform key). The lower half of the guest physical address space is private and the upper half shared (`privateLimit`); the split is fixed, the guest does not convert pages. A private page is given by frame with `populate`: the hardware clears the frame, records it as held (one guest page per frame, across the unit) and keeps the page in memory of its own, so no pointer the kernel has reaches guest data; contents can be supplied only before `activate`, zeros after. `reclaim` returns the cleared frame, and on an active guest the address cannot be populated again. A guest CPU from `makeCPU(entry:)` never shows its program counter, interrupt mask or instruction count; its registers are readable and writable only as the last exit disclosed (registers 0 to 6 both ways over a hypercall; the transferred register one way for a load or store of shared memory and for a system register access), and `skipInstruction` works once, after those two kinds of exit only. A fault on private memory reports the page address and the access kind with no width, register or value. Fetching from shared memory, or naming it to `attest`, is the guest exception `unprotectedAccess`. The counter offset is fixed at activation; list registers and interrupt files work as for any guest. The measurement is a SHA-256 chain over the geometry, then each populated page (address, digest of contents), each page reclaimed and each CPU (index, entry) before activation. The guest instruction `attest` writes a 104-byte report (tag, measurement, 32-byte challenge, HMAC-SHA-256 under a per-unit key) into private memory; `verifyAttestationReport` stands for the vendor's verification. `destroy` stops a CPU in the guest with `shutdown`. Nested virtualization is not offered to a confidential guest's CPU.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.6 item 2 names the three architectures and requires attestation reports for the guest, but the kernel's handling of such a guest (what it may give, take, read and emulate) can only be tested against hardware that enforces it. Keeping private pages in the hardware's own memory makes the confidentiality real in a hosted process, where a donated frame would stay readable through the kernel's pointer. A fixed address split is CCA's and needs no guest-side conversion protocol; it is the simplest rule that still gives the host shared memory to emulate devices in. Refusing to repopulate a reclaimed address is what stops a host from swapping guest data for zeros unnoticed (CCA's destroyed state, SNP's validation bit). Disclosure per exit follows what each architecture exposes for host calls and MMIO. The port has SHA-256 and HMAC (for the root of trust) and no asymmetric signature, so the report is authenticated with a key only the hardware holds and checked by the hardware; a guest and a kernel treat the report as opaque either way. The combination with nesting is left out because HV-002 requires independent support for it. `HostedMachineBenchmarks` holds a private access, a fault repaired, a report and a nested register access equal at 1 and 8,192 private pages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2063, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
