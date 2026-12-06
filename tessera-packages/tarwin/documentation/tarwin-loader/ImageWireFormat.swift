import DocKit

/// Conceptual documentation for the Tarwin native-image wire format, its
/// authenticated metadata and the link tables interpreted by the loader.
@DocPage(title: "Tarwin native image wire format", path: "tarwin/loader/image-wire")
enum TarwinLoaderImageWireGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Tarwin native image version 1 is an ELF64 `ET_DYN` file whose machine-specific executable content is accompanied by a small amount of authenticated Tarwin metadata. ELF supplies the segment and section container; it does not define Tarwin authority. Authority comes from the exact note inventory, the canonical target and entitlement text, the BLAKE3 image identifier and the hybrid signature transcript. A loader that accepts merely ELF-shaped bytes has not implemented the Tarwin format.
        """#)

        DocText("Layout discipline").docHeading(1).tocID("layout-discipline")

        DocText(#"""
        All Tarwin wire integers are little-endian and packed without implicit alignment or trailing bytes. Every table has an exact byte length derived from its element count and version. The immutable image is validated completely before the loader performs any write derived from it. Bytes after the end of a structure are not ignored as padding; they are evidence that the producer and loader disagree about the format.
        """#)

        DocText(#"""
        The Tarwin notes live in a `PT_NOTE` segment whose owner string is `Tessera\0`. A finalized launchable image carries exactly one each of note types 1 through 5 and 7, plus exactly one type 6 finalization record. An unsigned intermediate image may omit the signature note, but omission is not a second kind of launchable image: it is never executable authority. Note order and count are canonical because both affect the signing transcript and because duplicate metadata must not create ambiguity.
        """#)

        DocText("Identity and hybrid signature").docHeading(1).tocID("identity-and-signature")

        DocText(#"""
        Note type 1 is the 32 raw bytes of the image's BLAKE3 identifier. The identifier covers the exact immutable image bytes with the identifier field logically zeroed while it is computed. Note type 2 begins with the ASCII magic `TSG1`, a little-endian byte count and canonical RFC 8785 certificate-chain JSON, followed by the raw 64-byte Ed25519 signature and the raw 3309-byte ML-DSA-65 signature. There are no nested length prefixes around those fixed-size signature byte strings.
        """#)

        DocText(#"""
        The hybrid transcript is the ASCII domain separator `Tarwin native image v1`, one NUL byte, the raw 32-byte build identifier, then the train, target and entitlement note payloads in the canonical note order 4, 5 and 3, each preceded by its little-endian 32-bit byte length. Both signatures sign the same transcript. Accepting only one algorithm is not hybrid verification; treating certificate bytes, signature bytes or note order as implementation-defined is not the Tarwin transcript.
        """#)

        DocText("Loader tables").docHeading(1).tocID("loader-tables")

        DocText(#"""
        The `.tirload` section is the loader directory. Version 1 and version 2 share the same packed table model: relative relocations, authenticated-relative relocations, imports, runtime bindings, dispatch selections, static TLS offsets, a GPU count, feature bytes and, in the version that carries them, dispatch interpretation fields. Tables are contiguous and exact. Their contents are validated against the ELF section inventory and against the memory write set before they may direct a relocation, import binding, runtime selection or thread-local copy.
        """#)

        DocText(#"""
        Import records bind by module name and exported symbol identity rather than by layout accident. Runtime and dispatch records choose implementation slots only after the target feature evidence has been validated. Authenticated relocations may write only locations the format proves belong to the image's relocation surface. A foreign relocation write, even one produced from bytes inside the image, is invalid rather than executable input.
        """#)

        DocText("Initializers").docHeading(1).tocID("initializers")

        DocText(#"""
        The `.tirinit` section uses the `TINI` version 1 table. Entries are canonical in `(priority, function index)` order, carry nonzero type tags and refer to function indexes below the architecture's loader-defined bound. The loader seals the initializer plan when image installation finishes. Only then may the process consume records in load order on the thread context that owns them. Entry of the initial process is gated on completion of the process-main-thread initializers; late images use the loading-thread context.
        """#)

        DocText("Memory truth").docHeading(1).tocID("memory-truth")

        DocText(#"""
        File-backed writable data, relocation slots, RELRO coverage and executable segments are independent facts that must agree. `.tirimport`, `.tirfeat` and `.data.rel.ro` must be file-backed at the same file displacement in the writable, non-executable `PT_LOAD` and in the `PT_GNU_RELRO` extent claimed for them. After bindings are written the RELRO extent is sealed before execution. A protection plan is one byte per reservation page and is applied as a complete plan, not as independent best-effort page changes.
        """#)

        DocText(#"""
        The wire format therefore has one security shape: immutable bytes and signed metadata establish authority; loader tables describe writable effects inside narrowly proved extents; memory installation publishes the result only after the whole closure resolves; and page integrity rechecks every executable frame against the authenticated measurement when it is faulted in.
        """#)
    }
}
