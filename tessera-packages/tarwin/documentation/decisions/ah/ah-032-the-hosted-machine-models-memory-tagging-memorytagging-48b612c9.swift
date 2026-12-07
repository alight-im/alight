import DocKit

/// DocKit conversion of `AH-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-032 — The hosted machine models memory tagging (MemoryTagging.swift); host code itself is not…", path: "tarwin/decisions/ah/ah-032-the-hosted-machine-models-memory-tagging-memorytagging-48b612c9")
enum DecisionAH032TheHostedMachineModelsMemoryTagging48B612C9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted machine models memory tagging (`MemoryTagging.swift`); host code itself is not tag-checked, and `HostedProcessorFeatures.memoryTagging` stays false. A `HostedTaggedMemory` is host pages of the machine with one four-bit allocation tag per 16 bytes, all zero at first; tags belong to the memory, not to a mapping, so every mapping of a page sees the same ones. A logical tag is bits 56 to 59 of a pointer. A user page is checked only when it is mapped `.tagged` (which `map` and `protect` refuse unless its host memory is tagged memory of the same machine, and never for a shadow-stack page) and the CPU's mode, set with `setUserTagChecking`, is not `.disabled`; the mode is per CPU, starts disabled whenever a CPU comes online, and the kernel sets it when it switches threads. While the mode is `.disabled` a user pointer with a nonzero top byte is not a user address; otherwise the top byte is ignored as address. `userAccess` is a user instruction's access, within one page: `.synchronous` faults on any mismatch, `.asymmetric` faults a read and lets a write happen, latching a per-CPU flag that `takeAsynchronousTagFault` reads and clears. `HostedUserCopy` checks every granule a copy touches and fails the copy on a mismatch in either mode, writing nothing. `userStoreTags` needs whole granules and write access and stores nothing unless every page takes it; on a page not mapped `.tagged` tag stores are ignored and `userLoadTag` reads zero. The kernel's own accesses go through `kernelAccess`, checked synchronously when the CPU has `setKernelTagChecking` on, against tagged memory only. `randomTag(excluding:)` draws from a per-CPU generator seeded from host entropy. Saved tags are four bits a granule, even granule in the low half of the byte.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.11 and 14.3 say what the kernel does with tags and TarwinHosted section 7 says tagging is not offered hosted, which is about protecting host code; the kernel packages that keep tags with compressed and swapped pages, retag a heap on free and check user copies need hardware to run against on a host, as AH-024 did for shadow stacks. Tags on the memory are what the hardware has and what makes a shared page consistent. Failing the kernel's copy in both modes is section 13.11's "checks tags on kernel accesses to user memory through the copy routines": a copy that went ahead and reported later would have written through a stale user pointer on the user's behalf. Top-byte-ignore tied to the mode keeps every existing caller's rule that an address at or above 2^47 fails. The per-CPU asynchronous flag is the hardware's status register; reading it at kernel entry attributes it to the thread that ran. A check reads the tags of the granules touched through the cached translation, so it does not depend on how much memory is tagged or mapped; `kernelAccess` finds its region by binary search behind a one-region per-CPU cache (benchmark `testTagChecksDoNotGrowWithTaggedMemory`: 1 and 2,048 regions, 1 and 4,096 pages). The packed layout is the one tarwin-mm and `armMTEPackedTag` use.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2040, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
