import DocKit

/// DocKit conversion of `EX-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-040 — BindToInterface is the exact UTF-8 byte identity assigned to a NetInterface at…", path: "tarwin/decisions/ex/ex-040-bindtointerface-is-the-exact-utf-8-byte-identity-bfcf64d3")
enum DecisionEX040BindtointerfaceIsTheExactUtf8BFCF64D3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        BindToInterface is the exact UTF-8 byte identity assigned to a NetInterface at composition registration, never a NUL-terminated string or decimal rendering of the interface index. Empty clears the constraint. A serialized NetWorker serves exactly one interface generation, so accepting only that interface's exact name is enforcement: every bind, listener, stream and datagram egress in the worker is already confined to that interface. Unknown names reject as invalid instead of silently leaving traffic unconstrained. Multi-interface route selection and per-application interface policy remain network-service composition above this mechanism.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15.3 says only that BindToInterface is a string; §2.1 supplies UTF-8 without NUL termination but no namespace or clearing rule. Exact byte identity avoids inventing an encoding, empty-string clearing follows socket convention, and fail-closed rejection is the only safe behavior when the worker cannot know whether another generation owns the name.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 722, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
