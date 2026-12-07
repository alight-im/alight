import DocKit

/// DocKit conversion of `E2E-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "E2E-007 — Boot-configuration admission is validated end to end on both tarboot chains with…", path: "tarwin/decisions/e2e/e2e-007-boot-configuration-admission-is-validated-end-to-end-6df21195")
enum DecisionE2E007BootConfigurationAdmissionIsValidatedEnd6DF21195 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot-configuration admission is validated end to end on both tarboot chains with positive and negative archives signed by the same disposable identity. The positive cases are the canonical empty configuration and the one admissible debug flag, so a refusal of every flag cannot masquerade as policy enforcement. The negative cases are a kernel option (this train allows none), a noncanonical member order, an unknown flag, a repeated flag, a member outside the closed object, whitespace outside the canonical spelling, a noncanonical security-version integer and a noncanonical slot spelling; each must be refused on all three slot-A tries, after which the correctly signed slot-B control boots once and the protected state is the spent-A/fallback-B state. On the raw chain the exact malformed-configuration console line is required; the UEFI application reports only a generic authenticated-set refusal, so specificity there comes from the constant signer, positive controls, exact try count, fallback, absence of signature/rollback diagnostics and protected state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 says the boot configuration is canonical JSON and that flags and kernel options are allowed by the image signature, but does not say how negative admission is distinguished from authentication failure in a machine test. Holding the signer constant makes the control and refusal differ only in configuration content. tarboot's owner preparation remains the producer of the payload or application, test kernel and image members; the end-to-end harness only packs alternate signed archives and interprets the owner chains' consoles and protected state, avoiding a second boot implementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2997, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
