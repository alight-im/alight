import DocKit

/// DocKit conversion of `PR-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-018 — Device-key probe authentication uses a detached fixed-size hybrid signature object…", path: "tarwin/decisions/pr/pr-018-device-key-probe-authentication-uses-a-detached-fixed-277ef0e6")
enum DecisionPR018DeviceKeyProbeAuthenticationUsesA277EF0E6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-key probe authentication uses a detached fixed-size hybrid signature object: exactly the Ed25519 signature (64 bytes) followed by the ML-DSA-65 signature (3,309 bytes), with no header, chain or trailing bytes. Both halves sign the same canonical input `Tarwin probe image v1`, NUL, the exact image length as little-endian u64, then every immutable ELF image byte. Kernel verification builds that input in caller-pinned disjoint scratch, verifies both halves against independently trusted device-key public halves, and separately requires external this-device provenance plus absence of revocation under the §25.3 device/probe signer matrix. Compile-service signing emits no output bytes until both private-key operations return exact-size halves; the complete compile-and-sign pipeline likewise keeps image and signature in memory and invokes caller artifact writers only after verification, emission and signing have all succeeded. The canonical format and input encoder live in the freestanding probe core; primitive composition lives in a separate probe-security target so cryptographic workspace ownership does not become part of the probe dispatcher core. That target also provides the fail-closed `verifyAndPin` adapter: nonzero module/hook evidence and a complete valid hybrid verification are required before the native pin callback can run.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires the device key to sign a probe but does not define the detached signature object or signed bytes. Raw concatenation is sufficient because object type and exact length supply the format; adding header fields would create metadata that could diverge without adding evidence. Domain, length and complete image binding prevent reuse of device-key signatures across native images, JIT code or truncated probe bytes. Hybrid verification follows Tarwin's systemwide code-signing cryptography, while device provenance and revocation are necessarily independent trust-store evidence rather than bytes inside the artifact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 349, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
