import DocKit

/// DocKit conversion of `BO-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-125 — RV64SBIHartStartTransaction is the composition-owned rv64 HSM hart_start doorbell.", path: "tarwin/decisions/bo/bo-125-rv64sbihartstarttransaction-is-the-composition-owned-rv64-eea23108")
enum DecisionBO125Rv64sbihartstarttransactionIsTheCompositionOwnedRv64EEA23108 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `RV64SBIHartStartTransaction` is the composition-owned rv64 HSM `hart_start` doorbell. It validates the inventory request's hart identity under the same all-ones-sentinel exclusion startup admission applies, and the nonzero four-byte-aligned entry inside the architectural 56-bit physical-address space, before any ECALL; validation failure changes no machine state, so a corrected request may still be constructed. The transaction publishes the already written transition fields across a release fence, then issues exactly one ECALL through the architecture-supplied primitive with a0 the target hart, a1 the physical entry, a2 the opaque context, a6 function zero and a7 the HSM extension identifier. The opaque context is the value the started hart receives in a1 at its entry. Every SBI 2.0 error word through `noSharedMemory` is exact named evidence and the unrecognized remainder carries the raw word; `alreadyAvailable` is machine-visible proof the target is not stopped for this start rather than a reason to ring again. `hart_start` carries no acknowledgment of kernel entry, so success returns only the exact issued arguments and the startup drive remains the sole online-evidence owner; a refusal after the ECALL is terminal for that hart and is never retried, because it does not prove the doorbell never reached firmware.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SBI 2.0 §9 and Tarwin §6 require exact processor-startup evidence, but `hart_start` has no acknowledgement and a repeated doorbell can start the same hart twice. Total pre-call validation and one-shot terminal interpretation are therefore part of the machine contract rather than diagnostics policy. Keeping argument construction, release ordering and error interpretation beside the composition makes corrected validation failure safe without making firmware refusal look retryable. Tests: `RV64SBIHartStartTransactionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 164, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
