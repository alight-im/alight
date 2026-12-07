import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-loader/tests/LoaderExecutionProbe/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Loader execution probe", path: "tarwin/validation/loader-execution-probe")
enum LoaderExecutionProbeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Runs the kernel loader itself, compiled freestanding with Embedded Swift,
        inside a bare-metal QEMU guest on aarch64, x64 and rv64. It covers the
        "Loader and code signing" suite of Tarwin.md section 34.1.

            ./run.sh                 # all three ISAs
            ./run.sh aarch64         # one ISA
            CAPTURE_DIR=out ./run.sh # also keep loader-<isa>.capture

        It needs `swiftc`, `clang`, `ld.lld` and `qemu-system-<isa>` on `PATH`. The
        freestanding compile uses `$EMBEDDED_SWIFTC`, then `$SWIFTC`, then `swiftc`;
        the compiler must be a swift.org toolchain carrying the Embedded Swift
        standard library for the bare-metal targets, which Xcode's `swiftc` does not.
        """#)

        DocText("What runs").docHeading(1).tocID("what-runs")

        DocMarkdown(#"""
        The guest links the real `TarwinSecurity` and `TarwinLoader` sources and the
        architecture package's memory routines; nothing is replaced by a host model.
        Each guest judges a signed image of its own machine and pins that image's
        root as its only trust anchor.

        - aarch64: `tessera.init` from the interop fixture archive, signed outside
          this repository's code. `Extract.swift` takes it and its root certificate
          out of the archive on the host.
        - every machine: `probe-fixture` (`Sources/ProbeFixture`) lays out a minimal
          executable of the machine and the signed `ProbeLib` framework its one
          package import resolves. On aarch64 this is a second executable beside the
          independently signed image; on x64 and rv64 it is the image under test. The
          executable carries one executable page with the fixed-tag
          `_tarwin_process_start` landing pad, typed local function entries and
          returns; a writable data fragment with RELR, authenticated,
          function-import, runtime-entry, dispatch and TLS slots, one CPU feature byte
          and one DISPATCH64 data field; file and zero-filled TLS storage described by
          a small PT_TLS template; the loader-record directory for those slots;
          dispatch candidates, its TLS record and feature byte; two canonical-order
          native initializer records; and the machine's baseline target note. The
          framework carries one exported tagged entry, one initializer and its own
          PT_TLS template of distinct file-backed bytes in a small writable data
          segment. Both are
          signed with the kernel's own Ed25519 and ML-DSA-65 code under a probe-only
          root (decision LD-128). The fixture writes nothing unless the loader admits
          both images on the host.

        | Suite | Cases |
        | --- | --- |
        | `loader-image` | signed image admitted; altered code, altered entry, either altered signature, edited train note, unpinned root, signer class not accepted |
        | `loader-expiry` | expired delivery unit, expired certificate, revoked build identifier |
        | `loader-target` | later train, missing CPU feature, other architectures, altered and expired together |
        | `loader-page` | page verified at page-in; outside the segment; altered after load (code and padding); image stays invalid afterwards |
        | `loader-binding` | on x64/rv64 the signed image's own RELR, authenticated, import, runtime, dispatch, TLS, feature and DISPATCH64 field records stage and bind to their validated destinations, dispatch selects its featureless default without the optional feature and its preferred candidate with it, the slot and referring data field receive the same selected virtual address, the TLS slot receives the initial layout's signed TP-relative symbol offset, the feature byte tracks the same CPU state, and a missing import resolution, missing runtime resolution or unavailable feature observation rolls every earlier write back including the field; on aarch64 the independently signed image's eager import is installed in process-key storage form and a missing resolution rolls the slot back |
        | `loader-tls` | on x64/rv64 the relocated template initializes an initial thread block with its file-backed bytes copied, BSS zeroed and trailing allocator bytes preserved; on every machine the closure's signed ProbeLib framework supplies its own distinct PT_TLS template for the late-image case: after the executable's initial layout closes its 64 KiB surplus, the framework's block gets a distinct signed TP-relative offset and initializes both existing thread blocks from the framework's relocated bytes, while overlapping thread blocks are refused before any write |
        | `loader-initializers` | on x64/rv64 the signed `.tirinit` plan emits nothing before its one-way seal, then emits exactly the signed canonical `(priority, function index)` order rather than text order |
        | `loader-process` | on every machine a missing `ProbeLib` is refused as `TIR-RT-0200` with nothing installed; the signed `ProbeLib` framework is then admitted, opened and installed before the executable, the executable import resolves through the framework's real dynamic export index, the process main thread receives the framework initializer before the executable's two canonical initializers, the first-user-entry gate refuses entry until they are emitted and again when the entry page is not executable, then produces the exact startup PC, bootstrap argument, fixed type tag and system-call interval, and process unload removes and closes images newest first |
        | relocations | relative (RELR) and authenticated relative applied to staged memory; overflow and untagged records refused without writing |

        A passing case prints `suite<TAB>case<TAB>outcome`; a failing one prints
        `FAIL suite case` and the run fails. `loader-cost` rows give the instruction
        count of admission, a refusal, one page-in and each relocation pass
        (`-icount`, so they are repeatable). The run ends with the
        `tarwin-loader-relocation-coverage` capture described in
        `conformance/README.md`, emitted only when both kinds were observed.
        """#)

        DocText("Limits").docHeading(1).tocID("limits")

        DocMarkdown(#"""
        - The repository-generated closure images are signed by this repository's own
          signing code, so signer and verifier share an implementation for them; the
          aarch64 image-integrity input keeps its independent signer. Their import resolution input
          is the probe's trusted constant in the direct-binding suite; the process-closure
          suite separately resolves the same import through the signed framework's real
          export index. GPU records remain absent. Dispatch and feature-byte state are
          exercised against a trusted CPU snapshot both with and without the optional
          feature, plus a refusal when feature observations are unavailable. Initial
          and later-image TLS memory initialization run through the loader's real
          layout and template code; the later-image case uses the signed ProbeLib
          framework's own distinct authenticated template, admitted as a second image
          of the dependency closure, and its two destinations are quiescent by
          construction rather than running threads stopped and resumed by process
          management. The
          independent aarch64 image has no relocation write before its import, so its
          rollback case proves a refusal leaves that slot in its signed state;
          rollback of earlier relocation writes is the x64/rv64 case above. The
          aarch64 closure suite uses the repository-signed executable only for closure
          resolution and initializer ordering; it does not replace the independent
          image's authentication, page-integrity or process-key import evidence.
        - On aarch64 authenticated relocations are signed with `pacia` under a key
          the boot code installs, and checked with `autia`. The kernel-facing
          implementation is `TarwinProcessKeys.ArmProcessKeySigner` over the security
          ports' process-IA leaf; this probe still uses its own boot-key signer so the
          loader records are exercised without the process-creation composition.
        - The probe proves the loader's closure ordering, sealed initializer
          invocation plan and first-user-thread admission gate directly, including
          the order a process main thread is given those records and the exact entry
          facts after them. Process creation itself, memory installation by the
          kernel's real process-memory installer and the thread machine's actual
          return to user mode are outside this core-loader probe.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
