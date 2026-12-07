import DocKit

/// DocKit conversion of `AA-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-010 — An aarch64 kernel thread stack is validated as exactly two contiguous 16 KiB writable…", path: "tarwin/decisions/aa/aa-010-an-aarch64-kernel-thread-stack-is-validated-as-f00fbcf7")
enum DecisionAA010AnAarch64KernelThreadStackIsF00FBCF7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An aarch64 kernel thread stack is validated as exactly two contiguous 16 KiB writable data pages with an unmapped guard page immediately below, plus separate nonzero contiguous page-aligned shadow storage that does not overlap in either virtual or physical space. The initial GCSPR value is the last eight-byte slot of that shadow storage; context initialization writes the first thread-entry return target there while the storage is still ordinary writable memory, then the composition publishes the storage with its GCS treatment before activating a GCS context.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 fixes the 32 KiB stack, guard and shadow storage but not their validation or first-entry serialization. A context switch initially enters through `ret`, so a GCS-enabled first thread needs a valid first return entry even though no call chain exists yet; initializing before permission conversion avoids inventing a privileged write around GCS memory protections. The opt-in GCS switch also executes the architected GCS synchronization barrier at the migration boundary because writing GCSPR_EL2 alone does not order guarded-control-stack memory effects.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1467, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
