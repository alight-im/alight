import DocKit

/// DocKit conversion of `MM-217` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-217 — Where one root translates both halves (x64, rv64) the user root gets the kernel's half…", path: "tarwin/decisions/mm/mm-217-where-one-root-translates-both-halves-x64-rv64-86a17dfd")
enum DecisionMM217WhereOneRootTranslatesBothHalves86A17DFD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Where one root translates both halves (x64, rv64) the user root gets the kernel's half from `UserPageTable.adoptKernelHalf(memory:entry:)` (`UserTranslations` forwards it): the composition supplies, by position, the entries of the kernel template's root above the user range (`kernelRootEntries` of them, zero on aarch64), and they are stored as given through the table memory's writer, once, before the root is installed on any processor. TarwinMM never reads them back, changes them or releases what they name; teardown releases the root page and the user subtrees only. The composition must take the entries from a template whose top-level entries no longer change (rv64's `freezeTemplate`), so a kernel table added below them is seen through every root. `tarwin-mm/ports/tests/UserTranslationsProbeRv64` runs this on a hart: the Sv48 format, `RvUserInvalidator` over a one-hart `RvShootdownCarrier`, U-mode faults decoded by `rvMemoryFault` from the leaf TarwinMM's own lookup returns. `UserTranslationsProbeX64` is the same run in ring 3 of an x64 processor: the four-level format, `X64UserInvalidator` over a one-CPU `X64ShootdownCarrier` (INVLPG, a CR3 reload without PCIDs), faults decoded by `x64MemoryFault`, with SMEP and SMAP on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13 gives each process a user address space and says nothing about how a root that the processor also walks for kernel addresses comes to hold the kernel's entries. `UserPageTable` already confined itself to the user part of the root and left the rest "to the composition", but the root is allocated inside `UserTranslations` and reached only through `TranslationTableMemory`, so the composition had no way to fill it that went through the gated writer (§25.2.1); the first rv64 run would have lost the kernel at the satp write. A closure of entries keeps TarwinMM free of the architecture packages (MM-194) and of any assumption about where the template lives: the rv64 kernel's own tables are deliberately outside the direct map. Copying top-level entries rather than sharing a table is what the architectures require (the root is per address space); freezing them is what makes the copy never stale.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2654, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
