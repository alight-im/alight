import DocKit

/// DocKit conversion of `LT-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-042 — probeAttach follows the wire the kernel's provider defines (PR-048, PR-049): the image…", path: "tarwin/decisions/lt/lt-042-probeattach-follows-the-wire-the-kernel-s-provider-65ca6704")
enum DecisionLT042ProbeattachFollowsTheWireTheKernel65CA6704 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `probeAttach` follows the wire the kernel's provider defines (PR-048, PR-049): the image buffer is the canonical image immediately followed by its detached device signature (an Ed25519 signature then an ML-DSA-65 signature, `ProbeLimits.signatureBytes`), and each map handle is a Memory object with `Read` and `Write` that the service created, in the order the image declares its maps. A buffer no longer than a signature, a point of zero, more than 64 maps, an invalid handle or a handle named twice is refused before the kernel is entered. `ProbeRingLayout` gives where a ring map's Memory object holds the count written (byte 0), the count read (byte 64) and the first record (byte 128), and the bytes such an object needs; `ProbeRingReader.init?(memory:capacity:recordBytes:)` builds the reader from the service's mapping of that object. The tests' own decoding of the call is gone: `ProbeKernelTests` enters `ProbeAttachCalls` over `KernelProbeSpace` on the three calling conventions (`Tests/LibTesseraNativeTests/ProbeKernel.swift`), which replaces the statement in LT-035 and LT-040 that the call has no provider.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 says the image is signed by the device key and that maps are shared with a service, and names neither the argument that carries the signature nor the object behind a map; the kernel settled both, and a library that passed ring-kind objects and an unsigned image, as LT-035 assumed, would be refused by every kernel. Refusing locally only what no kernel can accept keeps the kernel the one judge of an image. A reader built from the Memory object means a service cannot read the counts from the wrong place.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2214, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
