import DocKit

/// DocKit conversion of `PR-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-055 — tarwin-probe-build signs when given --signed-output with --device-seed…", path: "tarwin/decisions/pr/pr-055-tarwin-probe-build-signs-when-given-signed-output-4fc86ef6")
enum DecisionPR055TarwinProbeBuildSignsWhenGiven4FC86EF6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-probe-build` signs when given `--signed-output` with `--device-seed`, `--hook-identifier`, `--train` and `--hardening`. The seed file is exactly 32 bytes of host development keyring derivation input: it is moved into a temporary keyring, erased by that keyring, and derives the probe role's Ed25519 and ML-DSA-65 halves under context `probe device`. The signed output is the canonical ELF immediately followed by the detached hybrid signature, the exact byte string `Probe.attach` copies; optional artifact and concatenated public-identity outputs expose the evidence and verification identity without key material. Production device compilation still uses keyring-held key references through `buildAndSignProbeWithKeyring`; the seed mode is the host/offline signing composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires the compile service to emit a signed probe, while the command-line build tool previously stopped at unsigned text. Deriving both halves behind the keyring keeps private keys out of the compiler even in host signing, and concatenating image and signature removes any ambiguity in the attach wire bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 388, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
