import DocKit

/// DocKit conversion of `LD-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-028 — Bind QEMU TSG1 authentication to validated certificate chains and pinned leaf keys…", path: "tarwin/decisions/ld/ld-028-bind-qemu-tsg1-authentication-to-validated-certificate-b13418d1")
enum DecisionLD028BindQemuTsg1AuthenticationToValidatedB13418D1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Bind QEMU TSG1 authentication to validated certificate chains and pinned leaf keys: every boot-set, kernel, user-image and debug-SDK envelope must pass full chain structure, algorithm compatibility and certificate-signature verification before its hybrid payload signatures are admitted; both leaf public keys must exactly equal the independently enrolled raw keys, and chain validation uses explicit caller-pinned scratch disjoint from immutable inputs. RSA/ECDSA chain algorithms remain fail-closed in QEMU until primitives exist.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR section 29.4 makes certificate-chain verification part of signature verification rather than an optional informational check. Binding the validated leaf keys to the enrollment prevents a valid but untrusted chain from authorizing a boot artifact, while caller-pinned scratch preserves the loader's no-allocation boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 884, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
