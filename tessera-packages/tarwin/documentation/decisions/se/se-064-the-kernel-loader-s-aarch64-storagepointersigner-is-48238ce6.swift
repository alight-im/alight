import DocKit

/// DocKit conversion of `SE-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-064 — The kernel loader's AArch64 StoragePointerSigner is ArmProcessKeySigner in tarwin-security/random.", path: "tarwin/decisions/se/se-064-the-kernel-loader-s-aarch64-storagepointersigner-is-48238ce6")
enum DecisionSE064TheKernelLoaderSAarch64Storagepointersigner48238CE6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel loader's AArch64 `StoragePointerSigner` is `ArmProcessKeySigner` in `tarwin-security/random`. It borrows a pinned process `ArmProcessKeys` bank through `withImportIA` for every individual signature, checking the owning non-copyable process object, initial address-space root, job run gate and the live random epoch each time. The signing operation itself is a caller-supplied architecture primitive represented as a C function pointer over the lent two-word IA pair, target and modifier; the primitive installs process IA, executes PACIA, restores kernel IA before returning and returns zero only for refusal; `tarwin-security/ports` supplies that leaf as `tarwin_security_aarch64_sign_process_ia`. The signer carries pinned raw addresses in a small `ArmProcessSignerContext` because process keys, process execution and job tree are non-copyable kernel objects, and uses a C epoch reader rather than a capturing closure so the Embedded kernel profile does not allocate. Neither keys nor the primitive context may be retained outside one load.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 7.2 requires storage-form code pointers to be signed with the process's keys and section 25.2 gives each process its own IA bank, but neither specifies how the loader crosses from copyable loader state into non-copyable process objects without exposing or copying key material. Re-entering `ArmProcessKeys` for every signature makes ownership and VM-restore freshness inseparable from signing, while a small primitive boundary lets the architecture implementation enforce the register save/restore contract that Swift cannot express.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 263, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
