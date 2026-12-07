import DocKit

/// DocKit conversion of `IP-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-032 — The kernel recognizes a service error reply only when RESPONSE and ERROR are set, the…", path: "tarwin/decisions/ip/ip-032-the-kernel-recognizes-a-service-error-reply-only-c147fa93")
enum DecisionIP032TheKernelRecognizesAServiceErrorC147FA93 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel recognizes a service error reply only when RESPONSE and ERROR are set, the nonzero transaction header is valid, the body is exactly one 16-byte Error, and the error code is nonzero. Such an error is copied with its service subsystem, flags and detail into the Channel.call completion; malformed ERROR-tagged messages remain ordinary response payload for client wire validation, and no result handles are installed for a nonzero completion error.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 10.2 requires copying the service error but does not define malformed-error handling. Strict recognition only at the error-copying boundary avoids the kernel inventing a protocol-policing role for all service messages, while section 5.2 states that a nonzero completion error adds no result object; carrying handles anyway would make service-level failure observable as successful handle transfer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1409, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
