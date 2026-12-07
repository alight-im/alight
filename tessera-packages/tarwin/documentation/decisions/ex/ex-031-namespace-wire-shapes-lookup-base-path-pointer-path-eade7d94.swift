import DocKit

/// DocKit conversion of `EX-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-031 — Namespace wire shapes: lookup (base, path pointer, path length, rights, port, key)…", path: "tarwin/decisions/ex/ex-031-namespace-wire-shapes-lookup-base-path-pointer-path-eade7d94")
enum DecisionEX031NamespaceWireShapesLookupBasePathEADE7D94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Namespace wire shapes: lookup (base, path pointer, path length, rights, port, key); list (directory, cursor, out pointer, out length, port, key); create (directory, name pointer, name length, kind, options, rights, port, key); delete (directory, name pointer, name length, options, port, key); rename (from directory, from name pointer, from length, to directory, to name pointer, to length, options, port, key); info/displayPath (node, out pointer, out length, port, key); setAttributes (node, attributes pointer, port, key); sharedContainerOpen (id pointer, id length, rights, port, key); fileOpen (node, mode, port, key); nodeWatch (node, mask) synchronous returning the Watch handle; watchRead (watch, out pointer, out length) synchronous returning bytes. Paths travel by pointer because byte-level syntax validation requires a fault-recoverable copy the provider must not perform. Lookup preflights type only: whether Traverse is needed depends on path depth. File.open derives its preflight rights from the mode bits (Read needs Read, Write/Append/Truncate need Write). A zero handle with zero kind preflights the completion port only, for the operations with no object argument.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes operation semantics and rights in prose but not wire shapes; whether rights can be preflighted statically follows from whether they depend on user-memory content or object state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 713, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
