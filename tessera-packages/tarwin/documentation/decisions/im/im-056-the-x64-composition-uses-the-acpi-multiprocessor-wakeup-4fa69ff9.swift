import DocKit

/// DocKit conversion of `IM-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-056 — The x64 composition uses the ACPI multiprocessor wakeup mailbox when the MADT publishes…", path: "tarwin/decisions/im/im-056-the-x64-composition-uses-the-acpi-multiprocessor-wakeup-4fa69ff9")
enum DecisionIM056TheX64CompositionUsesTheAcpi4FA69FF9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 composition uses the ACPI multiprocessor wakeup mailbox when the MADT publishes one in the IM-055 shape, one Appendix A.1 `acpiNVS` memory-map entry covers its whole page, and its command word is Noop before first use; otherwise it uses INIT-SIPI-SIPI. The mailbox changes only the doorbell: the copied trampoline, its per-start secondary root and their low-memory reservations remain the transition both mechanisms share. A mailbox request names the target APIC identifier and the copied trampoline's ACPI entry. ACPI requires the wakeup vector's code to be contained in one physical page below 1 MiB (or in the mailbox's OS area), not the entry address itself to be page aligned; the composition therefore writes the architectural mailbox fields directly rather than using the architecture package's optional serializer, which is stricter than ACPI and cannot express the trampoline's offset entry. It publishes the command last with the architecture's ordering fence and polls the command word with the architectural volatile load until firmware zeroes it, within the same start budget the processor-online wait uses. Once a request has been written a timeout refuses the boot rather than falling back to INIT-SIPI-SIPI, because ACPI has no cancellation and a second doorbell could start the same processor twice.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 permits either x64 start mechanism. The specification does not state where ownership of the mailbox is proven or how long acknowledgment may take; the memory-map kind is the only ownership evidence the boot chain carries, and the existing start budget bounds boot without leaving ambiguous concurrency. Keeping the low-memory transition for both mechanisms reflects the architecture package's validator, which requires the secondary root below 4 GiB and the copied page below 1 MiB even though the mailbox enters in long mode.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2299, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
