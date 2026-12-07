import DocKit

/// DocKit conversion of `BO-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-102 — The TPM CRB transport is locality zero only.", path: "tarwin/decisions/bo/bo-102-the-tpm-crb-transport-is-locality-zero-only-7a62025e")
enum DecisionBO102TheTpmCrbTransportIsLocality7A62025E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The TPM CRB transport is locality zero only. It validates the device-published command and response windows against caller-bound physical memory after locality assignment and command-ready, permits overlapping windows only as one identical extent, copies through ordered memory boundaries, issues exactly one start and treats bounded polling, malformed replies, device errors and locality-release failure as terminal transport failure with exact public failure evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 4.2 and 5.2 put the boot root-of-trust transport inside the kernel boundary but do not state CRB window ownership or failure handling. The command and response windows are device-published shared memory, so validating them after locality assignment and command-ready keeps a device from moving or aliasing the transaction underneath the driver; identical overlap is the only overlap because distinct overlapping windows would make ordering ambiguous. One start and bounded terminal failure preserve exact evidence instead of retrying a transaction whose device state is unknown. Tests: `TPMCRBTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3092, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
