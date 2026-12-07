import DocKit

/// DocKit conversion of `LD-154` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-154 — The conformance guest carries a signed native image of the machine it runs on.", path: "tarwin/decisions/ld/ld-154-the-conformance-guest-carries-a-signed-native-image-884db47b")
enum DecisionLD154TheConformanceGuestCarriesASigned884DB47B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest carries a signed native image of the machine it runs on. On aarch64 that image remains the interoperability boot set's initial process; on x64 and rv64 `probe-fixture` lays out and signs the image at guest-build time with the probe-only identity, and the host tool writes it only after the kernel loader itself admits it under its pinned root. The machine-dependent facts the cases supply — target features, fixed vector scale and the two other architectures — are compile-time fixture facts, not CPU probing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires the loader suite on target, but does not say how a conformance guest obtains signed images of every machine. Judging an aarch64 image on x64 and rv64 proves cross-machine parsing, not admission of the running machine's image. Building the image at fixture time keeps private key material fixed test data, preserves the signed-image invariant, and lets the same cases judge execution admission for the architecture they boot. Conformance guest `loader.*` cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2755, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
