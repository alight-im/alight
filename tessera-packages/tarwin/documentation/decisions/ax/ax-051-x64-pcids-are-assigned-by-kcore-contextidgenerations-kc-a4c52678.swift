import DocKit

/// DocKit conversion of `AX-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-051 — x64 PCIDs are assigned by kcore ContextIDGenerations (KC-025) with capacity…", path: "tarwin/decisions/ax/ax-051-x64-pcids-are-assigned-by-kcore-contextidgenerations-kc-a4c52678")
enum DecisionAX051X64PcidsAreAssignedByKcoreA4C52678 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 PCIDs are assigned by kcore `ContextIDGenerations` (KC-025) with capacity `x64PCIDCapacity` (4096) and first identifier `x64FirstUserPCID` (1): PCID 0 stays with roots loaded without an identifier, which is every root before `x64EnablePCIDs` sets CR4.PCIDE. The scheduler's root switch is `switchX64UserRoot(…context:identifiers:cpu:epoch:processor:invpcid:)` in `AddressSpaceID.swift`. Because x64 has no instruction that invalidates on another CPU (INVLPGB aside) and a CPU that leaves an address space keeps its translations under the PCID, each address space carries an `X64TranslationEpoch` and each CPU an `X64ProcessorPCIDs` record of the epoch it last saw per PCID. An edit that is not sent to every CPU advances the epoch, sequentially consistent, before it reads which CPUs run the address space; the switching CPU is recorded as running it before the switch reads the epoch. The switch sets CR3 bit 63 (keep) only when the record holds the current epoch; otherwise the CR3 load drops the PCID. A CPU that completes an edit's invalidation calls `acknowledge`, which moves the record forward only from the epoch just before. When the allocator reports a flush owed (first switch of a generation), `x64InvalidateLocalContexts` runs INVPCID type 3 (`tarwin_x64_invpcid_all`), or without INVPCID changes and restores CR4.PGE, and the record is cleared. `tests/LiveTranslationProbe/run.sh` runs the switches on QEMU's emulated CPU when it has PCIDs and, when `/dev/kvm` is writable on an x64 host, on the host's CPU.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 requires PCIDs to avoid flushes on switches. The `MemoryTranslationRevocation` contract in tarwin-mm targets only CPUs the address space is resident on and requires that a CPU entering later either becomes a target or invalidates first; the epoch is that invalidation's trigger, and the two sequentially consistent steps on each side leave no order in which both miss. The record costs 32 KiB per CPU and one word read per switch; clearing it happens once per CPU per generation. QEMU 6.2's emulated CPU has no PCIDs, where the probe checks only that PCIDs stay off and the switch refuses. On a host CPU under KVM the probe is a real test of the keep decision: forcing keep to true made the read after an unsent edit return the old frame (failure 50).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2400, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
