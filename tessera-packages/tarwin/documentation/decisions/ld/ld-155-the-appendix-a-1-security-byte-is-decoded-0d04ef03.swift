import DocKit

/// DocKit conversion of `LD-155` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-155 — The Appendix A.1 security byte is decoded once in TarwinSecurity as BootSecurityState…", path: "tarwin/decisions/ld/ld-155-the-appendix-a-1-security-byte-is-decoded-0d04ef03")
enum DecisionLD155TheAppendixA1SecurityByte0D04EF03 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Appendix A.1 security byte is decoded once in `TarwinSecurity` as `BootSecurityState`, with `InstallationKind` shared by the loader and the security service. `LoaderBootSecurityState` and `LoaderInstallationKind` are type aliases of those canonical types; `LoaderSignerContext` and `KernelImageTrust` gain initializers that take the measured boot state, and `InstallationMode` gains `init(bootSecurity:)`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 25.3 and 25.5 make developer mode and installation kind boot-chain evidence for image trust, while section 25.6 makes developer mode, debug image and installation kind facts of attestation. Separate decoders and separate installation-kind enumerations would let those two consumers disagree about the same byte. Keeping type aliases preserves the loader interface while removing the duplicated representation; the convenience initializers accept the whole measured state so a composition cannot pair bits read at different times or from different boots. Tests: `BootSecurityStateTests`, `KernelImageTrustTests.testBootSecurityStateFormsTheTrustPolicy`, `SecurityCoreTests.testBootSecurityStateFormsTheAttestationModeInTheTranscript`; embedded gates: `check-security-core-embedded.sh` and `check-loader-core-embedded.sh` on aarch64, x64 and rv64.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2920, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
