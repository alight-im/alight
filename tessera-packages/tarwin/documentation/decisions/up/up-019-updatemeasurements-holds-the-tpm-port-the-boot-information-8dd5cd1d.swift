import DocKit

/// DocKit conversion of `UP-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-019 — UpdateMeasurements holds the TPM port, the boot information block's event log and the…", path: "tarwin/decisions/up/up-019-updatemeasurements-holds-the-tpm-port-the-boot-information-8dd5cd1d")
enum DecisionUP019UpdatemeasurementsHoldsTheTpmPortThe8DD5CD1D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UpdateMeasurements` holds the TPM port, the boot information block's event log and the trusted initial values of PCR 11 and PCR 12, and performs both update measurements through TarwinBoot's measured-root operation (log replay, live register check before and after, event published last). After a PCR 12 extension it also requires the published event to carry the digest the soft reboot verified against the manifest. Once an extension's outcome is unknown the state stops and nothing more is measured until firmware resets the registers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.4.3 and §29.3 step 2 require the log to describe the running software. Reusing the boot path's operation keeps one replay rule for the verifier; checking the event against the verified digest ties "verifies it" and "extends PCR 12 with its hash" to the same bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2105, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
