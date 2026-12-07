import DocKit

/// DocKit conversion of `AX-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-066 — x64 Linear Address Space Separation (CR4 bit 27, enumerated by CPUID.(7,1).EAX bit 6)…", path: "tarwin/decisions/ax/ax-066-x64-linear-address-space-separation-cr4-bit-27-ebc9db78")
enum DecisionAX066X64LinearAddressSpaceSeparationCr4EBC9DB78 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 Linear Address Space Separation (CR4 bit 27, enumerated by CPUID.(7,1).EAX bit 6) is armed per CPU at the first point where every fetch and data access is upper-half by construction: for the boot CPU inside `tarwin_x64_retire_transition_root` after the kernel root load (the primitive already proves its code, stack, return address, GDT and IDT upper-half), and for a secondary CPU in `tarwin_x64_secondary_high_half_entry`, a kernel-half stub the copied AP trampoline enters through a new handoff word at template offset 0xa0 before tail-joining the composition entry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LASS can never be armed in lower-half execution — the kernel entry and the trampoline run at low addresses, where the very next fetch would fault — so kernel entry cannot carry it the way it carries SMEP, SMAP, UMIP and CET. STAC lifts LASS for data accesses exactly as it lifts SMAP, so the copyin/copyout primitives need no change, while instruction fetches from the user half stay blocked even with AC set. The trampoline template is position-independent, so the stub address travels as published data written by `X64APTrampoline.encode`; a zero word falls back to the legacy direct jump for hand-assembled copies. On the development machine neither LASS nor CET is enumerated: probes compile the logic and the live-translation probe executes the retire path subleaf-1 CPUID read with the feature bit clear, but positive LASS execution waits for hardware, as in AR-059. The architecture AP trampoline itself is not yet probe-booted — the existing SMP probes bring their second CPU up through harness trampolines of their own — so the high-half handoff is validated here by assembly and link-boundary checks, serializer round-trip tests and the backward-compatible zero fallback; a probe that boots the real trampoline is follow-up evidence work.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2733, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
