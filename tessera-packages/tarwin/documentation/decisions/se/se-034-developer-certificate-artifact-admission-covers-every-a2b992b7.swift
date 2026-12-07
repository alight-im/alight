import DocKit

/// DocKit conversion of `SE-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-034 — Developer-certificate artifact admission covers every development build class: boot…", path: "tarwin/decisions/se/se-034-developer-certificate-artifact-admission-covers-every-a2b992b7")
enum DecisionSE034DeveloperCertificateArtifactAdmissionCoversEveryA2B992B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Developer-certificate artifact admission covers every development build class: boot sets, system images, system frameworks, applications and drivers. It never covers compile-service-finalized images, probes or JIT/dynamic code, because those artifact classes are specifically signed by the device key even when produced during development. A developer-signed boot set is additionally impossible on a certified installation, where §25.5 reserves boot-set admission to the Tessera release key.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.3 says developer certificates sign “development builds” and are accepted in developer mode, without restricting those builds to application-like images. Limiting them to applications, drivers and frameworks made conforming self-hosted system development impossible, while allowing the device-key artifact classes under a developer chain would erase the matrix's signer separation. The boot-set exclusion on certified installations composes the two normative rules rather than treating developer mode as authority to override installation identity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1464, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
