import DocKit

/// DocKit conversion of `LT-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-064 — launchInfoCreateURL(address:arguments:) is part of LibTesseraNative's startup surface.", path: "tarwin/decisions/lt/lt-064-launchinfocreateurl-address-arguments-is-part-of-ad997bab")
enum DecisionLT064LaunchinfocreateurlAddressArgumentsIsPartOfAD997BAB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `launchInfoCreateURL(address:arguments:)` is part of `LibTesseraNative`'s startup surface. It writes reason `url` and the typed optional URL field of the section 11.4 record into the same bounded zero-filled 64 KiB Memory object as `launchInfoCreate`: presence and length words first, then the URL payload, never added to the argument vector. The address is nonempty UTF-8 of at most 4,096 bytes and contains no ASCII control, space or delete byte; every launch argument is also checked as well-formed UTF-8 before any kernel entry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera.md section 11.4 defines the typed URL field and the cross-backend library exposes a URL-launch helper, but does not state how the no-allocation Tarwin backend validates raw byte strings. The portable library's bounds are used so a block made on Tarwin is accepted everywhere; validating UTF-8 is required by wire format v1 rather than optional policy, since the fields are Strings. `MemoryKernelTests.launchInfoCreateURLWritesTheTypedURLIntoKernelMemory` decodes a Unicode URL written through the kernel memory manager on all three calling conventions, and `launchInfoCreateURLRefusesMalformedInputBeforeEnteringTheKernel` proves empty, control-carrying, oversized and malformed UTF-8 input is refused without a kernel entry. The benchmark measures typed-URL creation with 64 arguments.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2914, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
