import DocKit

/// DocKit conversion of `AH-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-086 — HostedSecureElementMailbox itself has tarwin-boot's SecureElementRegisters shape…", path: "tarwin/decisions/ah/ah-086-hostedsecureelementmailbox-itself-has-tarwin-boot-s-4c7172df")
enum DecisionAH086HostedsecureelementmailboxItselfHasTarwinBootS4C7172DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedSecureElementMailbox` itself has tarwin-boot's `SecureElementRegisters` shape: 32-bit little-endian `load` and `store` over the whole mailbox register block, plus a one-microsecond `pause`. Out-of-range register-window accesses read all ones or are dropped, exactly as they are through the machine's device mapping. `TarwinArchHostedBoot` is then the empty conformance, as with the TPM window.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 requires a TPM or a SoC secure element implementing DICE with monotonic counters and sealed storage, but it does not name the hosted register-window adapter. Putting the exact three-member shape on the mailbox keeps the hardware model independent of tarwin-boot while letting tarwin-boot's own allocation-free driver run unmodified against real device behavior: busy timing, refused submissions, measurement-chain changes and transport failure rather than a scripted register file. One microsecond is only the bounded polling quantum the protocol leaves open; correctness never depends on it. Tests: `HostedSecureElementWindowTests.testTarwinBootsDriverDerivesMeasuresAndUsesCountersOnTheHostedPart`, `testTarwinBootsDriverSealsAndUnsealsToTheHostedMeasurementChain` and `testAHungPartIsATransportFailureByTarwinBootsOwnRules`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2960, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
