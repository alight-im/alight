import DocKit

/// DocKit conversion of `LT-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-065 — LaunchInfo(bytes:) is a strict borrowing view of untrusted launch memory, not a lenient cursor.", path: "tarwin/decisions/lt/lt-065-launchinfo-bytes-is-a-strict-borrowing-view-of-c6225c47")
enum DecisionLT065LaunchinfoBytesIsAStrictBorrowingC6225C47 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `LaunchInfo(bytes:)` is a strict borrowing view of untrusted launch memory, not a lenient cursor. It accepts no input larger than the cross-backend 64 KiB bound, no vector over 512 arguments and no argument over 4,096 bytes; every `String` field (arguments, URL, locale and working-directory hint) must be well-formed UTF-8 under wire format v1, while `intent` remains opaque bytes. A present URL must also be nonempty and free of ASCII control, space and delete bytes, the typed-URL shape every backend's reader accepts. Bytes after the complete record are ignored because the carrying Memory is page-sized rather than exactly the encoded length. The writer and reader share the wire format's existing UTF-8 validator rather than a second copy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera.md section 11.4 says no program lays out a launch block itself but does not state how the no-allocation native backend treats a writable or malformed Memory. The portable library's bounds are the interoperability contract, and section 10.3 makes String UTF-8 rather than arbitrary bytes. Rejecting the whole malformed view prevents a launcher or process from observing partial data that no conforming writer can produce, while ignoring trailing object bytes preserves the page-rounded memory form. `FastPathTests.launchInfoAcceptsThePortableBoundsAndOpaqueIntentBytes` proves the maximum vector, Unicode strings and non-UTF-8 opaque intent; `launchInfoRefusesMalformedStringsAndOutOfContractBounds` covers excess counts and lengths, invalid scalar encodings, malformed URLs and an oversized object. The benchmark measures strict decoding at 0, 64 and 512 arguments.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2918, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
