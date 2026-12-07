import DocKit

/// DocKit conversion of `IM-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-023 — The panic reset is PSCI SYSTEM_RESET over SMC on aarch64 (the kernel runs at EL2), the…", path: "tarwin/decisions/im/im-023-the-panic-reset-is-psci-system-reset-over-f837ed74")
enum DecisionIM023ThePanicResetIsPsciSystemF837ED74 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic reset is PSCI `SYSTEM_RESET` over SMC on aarch64 (the kernel runs at EL2), the SBI system-reset extension (warm reboot) on rv64, and on x64 the reset control register (port 0xCF9) followed by the keyboard controller's reset line. `tarwin-image-stage --machine-entry --machine-reset <address>` stands in for SBI firmware on an emulated rv64 machine entered in M-mode: its trap handler answers the system-reset call through a SiFive test finisher and every other SBI call with "not supported".
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 30.1 says a panic reboots; the mechanism is the platform's. x64 uses the port because the ACPI tables are not parsed by the composition yet; the FADT reset register replaces it when they are.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Triple fault on x64 (rejected: indistinguishable from a kernel bug to the platform).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2266, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
