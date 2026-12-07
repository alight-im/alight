import DocKit

/// DocKit conversion of `BO-148` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-148 — Every production ByteSource and ByteBuffer witness in TarwinBoot declares the same…", path: "tarwin/decisions/bo/bo-148-every-production-bytesource-and-bytebuffer-witness-in-024894c5")
enum DecisionBO148EveryProductionBytesourceAndBytebufferWitness024894C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every production `ByteSource` and `ByteBuffer` witness in `TarwinBoot` declares the same `@AnyContext` contract as the requirement it implements. These witnesses are bounded reads and ordered bounded writes of caller-pinned memory; none allocates, sleeps or owns a machine transaction. The annotated conformances are the measurement digest and label/storage bytes, the re-based windowed source and the TPM FIFO and CRB command scratches. `TpmPort.submit` deliberately remains outside the decision because it is a machine transaction and firmware-backed ports using the same protocol outside the kernel may block.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1's kernel profile already proved the requirement boundary nonblocking, but leaving the concrete methods unannotated made the checker treat the witnesses as sleepable and left TarwinBoot context diagnostics in the recovery composition. Annotating the exact byte-storage conformances makes the profile enforceable where the witnesses are defined without falsely claiming that TPM machine transactions are nonblocking byte storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 25, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
