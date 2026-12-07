import DocKit

/// DocKit conversion of `GP-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-057 — gpu.doorbell-revocation also runs on the rv64 machine, with the hart's hypervisor…", path: "tarwin/decisions/gp/gp-057-gpu-doorbell-revocation-also-runs-on-the-rv64-3f0b2ef2")
enum DecisionGP057GpuDoorbellRevocationAlsoRunsOn3F0B2EF2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `gpu.doorbell-revocation` also runs on the rv64 machine, with the hart's hypervisor extension turned on for that plan (`check-gpu-guest.sh` selects QEMU's spelling of it by version, `TARWIN_QEMU_RV64_CPU` overrides). The image, in HS-mode, installs an Sv48x4 G-stage translation (`GuestRadixTables`) that leaves the doorbell page unbacked, runs a kernel in VS-mode whose Sv39 tables are the client's address space and a client in VU-mode, and gives every guest-page fault on the page to `TvGpuDoorbellPage`. The client's system calls and the page faults of its own translation are delegated to the kernel (`hedeleg`); a load, a refused store or a fetch the device model faults is delivered to the kernel as an access fault (causes 5, 7 and 1) by writing its trap registers and resuming it at its vector; an accepted store resumes the client after the instruction. The machine reads the faulting instruction in place from the client's code page, which it mapped itself, to learn the width and direction, and accepts it only when the instruction's own address is the faulting one. The translation input of `DoorbellEnforcement.decide` is derived from the leaf `rvUserPageCached` makes for writable, non-executable device memory (PBMT IO, X clear); `writeWithoutRead` is false because the W-without-R encoding is reserved. The case first requires that the hart can host a world and fails, rather than passes, where it cannot. The hosting machine sets `vsstatus.UXL` to 64-bit before it enters the world. The case's sequence of expectations is written once for both architectures over a small set of names each supplies (the world switch, the client's tables, the exits, the port's leaves, the faults the kernel is expected to see). This amends GP-046, which said the case exists on aarch64 only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires doorbell attributes and revocation in the GPU suite on every accepted architecture, and GP-046 left rv64 out because OpenSBI enters the image in S-mode on a hart without the hypervisor extension; the extension is a property of the processor the plan asks QEMU for, not of the board, and the suite adapter's own rv64 machine already asks for it. An access fault is what RISC-V gives a kernel for a bus error on a device access, the counterpart of aarch64's synchronous external abort, and is distinct from the page faults (12, 13, 15) the client's own translation raises, so the kernel's registers show which party refused. Decoding from the code page instead of `htinst` keeps the case independent of whether the hart writes a transformed instruction, which is optional; the page is the machine's own immutable text, so nothing the client does changes what is decoded. A hart that implements `vsstatus.UXL` as writable resets it to zero, which is no register width, so the machine that creates the world must set it (QEMU 6.2 aborts otherwise). One body for the expectations keeps the two machines' evidence the same claim. x64 remains without the case: the plain q35 machine gives the image neither VMX nor SVM unless the host does, so it stays outside the plan rather than depending on the host's processor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2649, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
