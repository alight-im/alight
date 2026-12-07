import DocKit

/// DocKit conversion of `AR-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-077 — rv64 terminal power-off and reset use the SBI 2.0 SRST extension as an exact…", path: "tarwin/decisions/ar/ar-077-rv64-terminal-power-off-and-reset-use-the-3f173fcc")
enum DecisionAR077Rv64TerminalPowerOffAndReset3F173FCC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 terminal power-off and reset use the SBI 2.0 SRST extension as an exact architecture primitive (`tarwin-arch-rv64/Sources/TarwinArchRv64/SystemReset.swift`): the extension probe is BASE `probe_extension` for the ASCII SRST identifier, and `sbi_system_reset` carries only the ratified shutdown/cold-reboot/warm-reboot and none/system-failure operands. The wrapper returns nothing resembling success because an accepted transition never returns to the kernel instance; a returned word is one of the contract's failure errors or malformed firmware evidence for the power machine's recovery path. A system-ordering `fence rw, rw` precedes the call, while stopping other harts, quiescing devices and choosing shutdown versus reset remain power-composition policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.1 makes power-off/restart serialized terminal transitions and section 5.1 makes SBI 2.0 mandatory on rv64, but the architecture port had no named firmware primitive for the platform transition itself. Hiding retries or a fallback here would blur ownership: failure is a live-kernel result the power transition must recover from, while success is inherently unobservable. Tests: `SystemResetTests` covers exact operands and return-word classification; embedded/link gates cover the privileged ECALL boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3072, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
