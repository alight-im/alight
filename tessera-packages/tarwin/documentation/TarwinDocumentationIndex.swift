import DocKit

/// Root index of the Tarwin DocKit documentation tree and the ledger of the
/// markdown-to-DocKit conversion itself.
///
/// Every page under `tessera-packages/tarwin/documentation` is a `@DocPage`
/// Swift file, one file per page, sharded into one folder per subsystem so
/// parallel lanes produce disjoint Cairn merges. The original markdown under
/// `tessera-packages/tarwin/docs` remains canonical until the DocKit pipeline
/// renders this tree end-to-end; only then is the markdown deleted. Until
/// that point this index is the conversion-coverage tracker: each source
/// document is listed here with its conversion state, and the lane keeps
/// this ledger current in the same request as every conversion.
@DocPage(title: "Tarwin documentation", path: "tarwin")
enum TarwinDocumentationIndex {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This tree is the DocKit form of the Tarwin documentation. It separates three kinds of material that are easy to confuse: the requirement-by-requirement evidence ledger (what exists, what the evidence does not prove and what remains), the implementation decision ledger (the exact mechanism chosen where the specification leaves a design choice, with the reason and the tests that pin it), and the operator guide for repeating boot, hosted user-mode, macOS integration, conformance and release-packaging validation without mistaking one evidence class for another.
        """#)

        DocText(#"""
        Tarwin is still release-blocked. Hosted user-mode execution on macOS is real development evidence, but it is not native hardware acceptance and not a substitute for the reference-ISA conformance and performance gates. QEMU boots that stop at a recorded implementation boundary are evidence of the current boundary, not evidence that the rest of the chain works. A tool or emulator missing from a host produces missing harness evidence, not a passing result.
        """#)

        DocText("Pages").docHeading(1).tocID("pages")

        DocText(#"""
        Tarwin validation, boot and hosted operation (`tarwin/validation`) — the operator guide: evidence classes, the boot matrix and platform integration gate, boot-chain interpretation, hosted user-mode Tarwin on macOS, macOS machine preparation, release packaging validation, minimum coherent validation for a change and the documentation update rules.
        """#)

        DocText("Conversion coverage").docHeading(1).tocID("conversion-coverage")

        DocText(#"""
        This ledger tracks every markdown source of Tarwin documentation and its DocKit conversion state. States: `converted` means the page exists in this tree with the source's full content; `pending` means the source is not yet converted. The markdown originals are deleted only when the DocKit pipeline renders the converted tree end-to-end.
        """#)

        DocText(#"""
        `docs/validation.md` — converted to `validation/ValidationGuide.swift` as page `tarwin/validation`. Conversion note: markdown tables were unfolded into per-row text nodes because the DocKit core table surface is not yet landed; link targets that pointed at sibling markdown or harness files are rendered as named references in prose for the same reason.
        """#)

        DocText(#"""
        `docs/README.md` — pending. The canonical index; its content is partly embodied in this index page already and completes when the remaining ledgers convert.
        """#)

        DocText(#"""
        `docs/coverage.md` — pending. The requirement-by-requirement evidence ledger.
        """#)

        DocText(#"""
        `docs/decisions.md` — pending. The implementation decision ledger.
        """#)

        DocText(#"""
        `docs/spec-audit.md` — pending. The rolling audit of landed implementation evidence against the specification.
        """#)

        DocText(#"""
        `conformance/e2e/README.md` — pending. The end-to-end boot harness contract, owned beside its package; the conversion covers it as a boot-subsystem page without moving the generated boundary ledger `boundaries.tsv`, which the harness rewrites and which is never documentation content.
        """#)

        DocText(#"""
        `packaging/README.md` — pending. The release-packaging contract, owned beside its package.
        """#)

        DocText(#"""
        Package-owned specifications and wire formats beside their packages — pending survey. Each converts into its subsystem shard, one page per document.
        """#)
    }
}
