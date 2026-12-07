import DocKit

/// DocKit conversion of `LD-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-128 — The spec's loader conformance row (section 34.1) needs a signed image of each target…", path: "tarwin/decisions/ld/ld-128-the-spec-s-loader-conformance-row-section-34-9eaff6f1")
enum DecisionLD128TheSpecSLoaderConformanceRow9EAFF6F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The spec's loader conformance row (section 34.1) needs a signed image of each target, and the only signed fixture in the tree is an aarch64 image signed with a host OpenSSL that has ML-DSA. `probe-fixture` (`tarwin-loader/Sources/ProbeFixture`) makes the x64 and rv64 images for the loader execution probe without a host cryptography library: it lays out a minimal ELF64 image under the Tessera profile (one executable page, an empty `TLD1` directory, the machine's baseline target note, initial-process profile), computes the build identifier and signing message with `TarwinLoader`, and signs with `TarwinSecurity`'s Ed25519 and ML-DSA-65 under a hybrid chain whose certificates it encodes itself in the profile of TIR section 29.4. The keys derive from fixed public labels and the subject names say "Probe Only"; the root is a pin linked into a probe guest and may be enrolled nowhere else. The tool emits nothing unless complete execution admission accepts the image on the host. The aarch64 guest keeps the interop image so one machine still verifies an independently produced signature.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2443, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
