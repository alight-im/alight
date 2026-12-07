import DocKit

/// DocKit conversion of `BO-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-052 — tarboot authenticates the kernel image's own section 7.1 note 2 before installing it…", path: "tarwin/decisions/bo/bo-052-tarboot-authenticates-the-kernel-image-s-own-section-2829722b")
enum DecisionBO052TarbootAuthenticatesTheKernelImageS2829722B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tarboot authenticates the kernel image's own section 7.1 note 2 before installing it (`authenticateBootKernelImage`): the build identifier is recomputed as BLAKE3-256 of the image with note 1 zeroed and the two signature values removed, checked against the revocation list, and both signatures are verified over the native-image transcript (`"Tarwin native image v1"`, NUL, identifier, then length-prefixed train, target and entitlements) against an enrolled root at the trusted instant. The boot proceeds only when the kernel's signer class is the class that signed the boot set. The kernel image's entitlement note is authenticated but grants nothing: the kernel is the authority entitlements are checked against.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.2 has tarboot verify the boot set and section 7.1 gives every image, the kernel included, a signature note, but no section says who checks the kernel's: the loader that checks every other image is the kernel itself and cannot verify itself. An archive signature alone would let a validly signed archive carry a kernel signed for another purpose. Using the loader's transcript keeps one image-signature format; requiring one signer class keeps a developer-signed kernel out of a release boot set.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1740, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
