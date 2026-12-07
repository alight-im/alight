import DocKit

/// DocKit conversion of `VM-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-023 — tvmm implements a bounded measured-boot TPM profile rather than a mutable…", path: "tarwin/decisions/vm/vm-023-tvmm-implements-a-bounded-measured-boot-tpm-profile-9fbb1a22")
enum DecisionVM023TvmmImplementsABoundedMeasuredBoot9FBB1A22 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm implements a bounded measured-boot TPM profile rather than a mutable general-purpose TPM emulator: a SHA-256 PCR bank, TPM-controlled host entropy, capability discovery, preprovisioned ordinary/counter NV indexes, password sessions and the locality-zero TIS FIFO. Runtime NV define/undefine is outside the profile; unsupported commands fail with `TPM_RC_COMMAND_CODE`, and VM composition supplies platform/NV authorizations plus entropy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.2 requires a virtual TPM for direct-Tarwin and UEFI guests but does not state which TPM command surface a Tessera VM may invent. Persisting only explicitly composed NV indexes keeps snapshot and migration ownership exact instead of allowing a guest to create durable host state invisible to the VM image. Failing unsupported commands preserves the architectural boundary without approximating cryptographic objects or policy semantics tvmm does not implement.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1425, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
