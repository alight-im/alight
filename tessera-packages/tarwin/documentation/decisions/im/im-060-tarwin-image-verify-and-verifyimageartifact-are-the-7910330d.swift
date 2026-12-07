import DocKit

/// DocKit conversion of `IM-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-060 — tarwin-image-verify and verifyImageArtifact are the independent verification boundary…", path: "tarwin/decisions/im/im-060-tarwin-image-verify-and-verifyimageartifact-are-the-7910330d")
enum DecisionIM060TarwinImageVerifyAndVerifyimageartifactAre7910330D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-image-verify` and `verifyImageArtifact` are the independent verification boundary for linked and signed image artifacts. An unsigned image is admitted only through the loader's unsigned-artifact inspection; a signed image is admitted only when its structure, recomputed build identifier, transcript and hybrid proof all verify. A structurally signed image whose proof fails is exact `signatureProofInvalid` evidence, note 7 is cross-checked against the required role, and the report carries the build identifier, train versions, target, feature count, scalable-vector evidence, entitlements, segment census and entry facts the artifact proved. With `--authenticate`, the single-image command then runs production native-image authentication over the embedded proof using independently supplied enrolled roots, canonical revocations and a trusted Unix instant. Boot-set verification proves tarboot's archive structure, inventory, member digests and canonical configuration plus every native-image role; with `--signature` it first authenticates the detached TSG1 archive proof, then authenticates the kernel through tarboot's production kernel-image boundary and init, the DeviceKit manager, LibTessera and every policy-named driver through the loader's production native-image boundary. Each member's enrolled signer class is reported, only the kernel must share the archive signer class (BO-052), and the canonical configuration is admitted under the archive signer class. Without `--signature`, boot-set verification is internal artifact evidence rather than boot authority. Chain enrollment, signer policy, train admission and CPU admission remain the consumer's platform decisions.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 7.1 and 7.5 make the loader the consumer of image structure and signatures, while release reproduction needs evidence about artifacts their producer did not just build. Composing tarboot's and the loader's own inspections avoids a second interpretation of the formats, keeps platform policy outside artifact integrity evidence and makes altered signed content a proof failure rather than a malformed-image collapse. Authenticating every native member matters because the whole-archive signature covers their bytes but does not itself prove that each embedded section 7.1 proof is unrevoked, enrolled and well formed. Tests: `ImageVerificationTests`, `BootSetSignatureVerificationTests`, `BootSetVerificationTests` and `VerifyCommandTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 226, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
