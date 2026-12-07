import DocKit

/// DocKit conversion of `AH-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-051 — HostedTPMWindow (RootOfTrustWindow.swift) is the root of trust's register window with…", path: "tarwin/decisions/ah/ah-051-hostedtpmwindow-rootoftrustwindow-swift-is-the-root-of-d9082926")
enum DecisionAH051HostedtpmwindowRootoftrustwindowSwiftIsTheRootD9082926 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedTPMWindow` (`RootOfTrustWindow.swift`) is the root of trust's register window with the six members of tarwin-boot's `TPMFIFORegisters` (`access`, `setAccess`, `status`, `setStatus`, `receive`, `send`), each one register access, made either over the chip's bus (`init(_:)`) or over a device mapping of it (`init?(machine:mapping:)`, refused for a mapping shorter than the window). Through a mapping that is gone, loads read all ones and stores are lost. The window does not serialize commands.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 gives the kernel a TPM, and the kernel's transport (`TPMFIFO`, a `TpmPort`) is generic over its registers; with the shape in the port, an empty extension in a higher package runs that transport, and everything written against `TpmPort`, on the hosted chip instead of a scripted port per test. All ones is what an undecoded bus reads and what `TPMFIFO` takes for an absent device. Serializing is the transport owner's on hardware too (AH-045).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2059, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
