import DocKit

/// DocKit conversion of `SE-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-060 — ProtectedMemoryPort has two implementations for real translation hardware, both in…", path: "tarwin/decisions/se/se-060-protectedmemoryport-has-two-implementations-for-real-3deaffc4")
enum DecisionSE060ProtectedmemoryportHasTwoImplementationsForReal3DEAFFC4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ProtectedMemoryPort` has two implementations for real translation hardware, both in `TarwinSecurityKernel` (`HardwarePorts.swift`) and generic over a small hardware protocol. `AliasProtectedMemoryPort` gives each CPU one alias slot (a leaf entry and the address it translates): a store writes the architecture's writable non-executable leaf for the target frame into the slot, invalidates that one address, stores through it, clears the entry and invalidates again. `KeyedProtectedMemoryPort` has no alias: the run is mapped under a protection key whose write-disable is set, and a store clears it on the storing CPU for its duration. The instruction-level conformances are in the new package `tarwin-security/ports` (`TarwinSecurityPorts`): `X64ProtectedAlias` (INVLPG), `X64ProtectionKey` (IA32_PKRS; refuses key 0), `Aarch64ProtectedAlias` (leaf built from the direct map's block attributes with the page bit and the frame, `TLBI VALE1IS`; generic over the kernel's interrupt mask) and `Rv64ProtectedAlias` (`SFENCE.VMA` of the address). The current CPU comes from a `ProtectedPortCPUs` the composition supplies, since no architecture package exports one. The alias slot's leaf table is the gate's own writable state, not protected data. Arm permission overlays are not used.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2.1 names the alias, the overlay and the key and is silent on their shape in code; SE-059 left the port to the architecture. The ports package sits in `tarwin-security` because the architecture packages belong to other areas and already export every primitive needed. The slot's table cannot itself be read-only without a second gate to write it; it names no protected frame while closed. `TLBI VALE1IS` is the only single-page invalidation the aarch64 package exports, so the alias's invalidation is broadcast there and local elsewhere; the alias address is per CPU, so no other CPU holds a translation for it. The aarch64 package keeps POE off, so an overlay would guard nothing (tests `HardwarePortTests` on a host model of translation with `mprotect` and per-CPU alias pages; benchmark `HardwarePortBenchmarks` at 100,000 records and 512 CPUs; `ports/check-embedded.sh`; on-target suite `security-protected-data` of `tests/SecurityExecutionProbe`). No kernel image constructs either port yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2518, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
