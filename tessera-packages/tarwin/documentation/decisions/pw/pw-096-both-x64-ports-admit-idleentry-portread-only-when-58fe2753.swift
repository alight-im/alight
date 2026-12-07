import DocKit

/// DocKit conversion of `PW-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-096 — Both x64 ports admit IdleEntry.portRead only when the board gives them an…", path: "tarwin/decisions/pw/pw-096-both-x64-ports-admit-idleentry-portread-only-when-58fe2753")
enum DecisionPW096BothX64PortsAdmitIdleentryPortread58FE2753 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Both x64 ports admit `IdleEntry.portRead` only when the board gives them an `X64PortReadIdle`, and `X64IdlePort` also needs an `X64IdleInterruptWake`; port zero is never admitted. The read is done with interrupts masked, after the same waiting mark and second look as HLT, and is followed by one read of the board's settle port when it names one. A board makes an `X64PortReadIdle` only for a processor that keeps its caches coherent in every port-read state without the kernel turning bus-master arbitration off or flushing caches.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The chipset holds the processor until an interrupt is pending and leaves it pending, so the read needs no unmasking; a store to a wake word does not end it, hence the wake that can ask for an interrupt. Chipsets stop the processor a few instructions after the read; the settle read (the power-management timer, by convention) keeps those from being the idle loop's. An `IdleEntry` carries a port and no C type, so the port cannot tell a C3 that needs `ARB_DIS` or a cache flush from a C2 that does not; that knowledge is the board's, and without it the states stay withdrawn.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1880, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
