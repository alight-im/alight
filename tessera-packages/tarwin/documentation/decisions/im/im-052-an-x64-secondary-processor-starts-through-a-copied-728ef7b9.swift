import DocKit

/// DocKit conversion of `IM-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-052 — An x64 secondary processor starts through a copied trampoline page and a secondary…", path: "tarwin/decisions/im/im-052-an-x64-secondary-processor-starts-through-a-copied-728ef7b9")
enum DecisionIM052AnX64SecondaryProcessorStartsThrough728EF7B9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 secondary processor starts through a copied trampoline page and a secondary page-table root built fresh for every start: the root is one reserved frame whose upper half copies the kernel root's entries as they stand (the direct map, the startup ranges and the image exactly as the boot processor translates them) and whose lower half carries nothing but an identity mapping of the trampoline page, down a chain of zeroed frames of the ordinary allocator. The boot processor publishes the trampoline's boot fields — its own CR0, CR4 and EFER with the long-mode-active bit hardware alone may write masked off, the secondary root, the thread stack top, the control block, the composition entry and the shadow-stack token at the idle shadow stack's end — then sends INIT, waits ten milliseconds, and sends the startup IPI twice two hundred microseconds apart. The started processor's first upper-half act is switching to the kernel's own root: the secondary root is a transition artifact that never outlives the boot it serves. The composition identifies the processor by the x2APIC identifier the trampoline hands it, refuses it when its CPUID feature snapshot differs from the boot processor's, and the processor never comes online: the boot processor's wait refuses the boot, as the unsupported-processor rule (IM-039) demands.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The trampoline template (the architecture package's) validates what the transition can express: the root below 4 GiB, the page below 1 MiB, the entry fields aligned. INIT-SIPI-SIPI with the MP-specification waits is the universal x64 start; the ACPI mailbox is the alternative the same template serves, but composing it requires the per-processor mailbox address from the MADT's multiprocessor-wakeup structure, which the inventory walk does not yet surface. Copying the kernel half per start rather than sharing it means no write the boot processor later makes to its own root can mistranslate a processor mid-transition.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Keeping one secondary root for all starts (rejected: a root shared across starts must be invalidated and rebuilt under the same constraints, and per-start construction makes staleness impossible by construction); mapping the trampoline into the kernel's own root (rejected: an executable low-half identity alias in the root every processor shares is exactly the translation section 7.6 refuses); starting every processor at once (rejected: one at a time matches the other architectures and makes a failed start name its processor).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2295, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
