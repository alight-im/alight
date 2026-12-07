import DocKit

/// DocKit conversion of `ST-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-081 — Appendix A.5 extended-attribute payloads use exact byte strings rather than paths or text.", path: "tarwin/decisions/st/st-081-appendix-a-5-extended-attribute-payloads-use-exact-c0c7020b")
enum DecisionST081AppendixA5ExtendedAttributePayloadsC0C7020B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Appendix A.5 extended-attribute payloads use exact byte strings rather than paths or text. A name is nonempty, contains no zero byte and is otherwise opaque. `getXattr` input is the name and its output is the exact value. `setXattr` input is `name 0x00 value` at offset zero and unconditionally creates or replaces; the value is opaque, may be empty and may contain zero bytes. `removeXattr` input is the name. `listXattr` output is every name, each followed by one zero byte, sorted bytewise; empty output is an empty list. These are format rules only: a backing filesystem may still refuse names, sizes or node kinds it cannot represent. Host-folder volumes apply them through file-descriptor xattr operations beneath the grant root, never by following a symlink.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 20.5 and Appendix A.5 name the four operations and their share directions but do not define how names and values occupy the input and output Memory shares. Zero-terminated concatenation is already the A.5 pattern for multi-part pathname payloads; making values opaque after the first separator preserves arbitrary bytes, while sorted names give callers one stable wire answer. Leaving sizes and node kinds to the backing filesystem avoids inventing a portable quota the specification does not state. `HostFolderTests.testXattrsRoundTrip` covers binary and empty values, replacement, sorted listing, removal, malformed input, the granted root itself, short-output failure without a partial prefix and read-only behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2881, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
