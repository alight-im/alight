import DocKit

/// Conceptual guide to the signed-probe compiler and artifact pipeline.
@DocPage(title: "Tarwin signed probe pipeline", path: "tarwin/probes/signed-pipeline")
enum SignedProbePipeline {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Tarwin probe is not a loadable module in the ordinary operating-system sense. It is one Embedded Swift module whose reachable control flow has been statically verified, whose native text is linked into a relocation-free canonical image, and whose exact image bytes are authenticated by the device key in the probe role. The compile service, the canonical artifact and the kernel attach path are one evidence chain: a kernel may execute only the bytes that were verified, bound, signed and parsed as the same immutable object.
        """#)

        DocText("Pipeline").docHeading(1).tocID("pipeline")

        DocText(#"""
        The pipeline begins with `probeCompilerArguments` and `ProbeKit.swift`. The author writes `probe(_:) -> ProbeVerdict`; the kit exposes only word-valued helper calls, so probe source never names a kernel pointer. The compiler is invoked under the target's kernel code model: no red zone, no floating-point or vector registers, strict concurrency checking and the architecture's forward-edge and backward-edge hardening flags. Because the frontend verification and native-code generation are two driver invocations, the compile service first copies both Swift inputs exactly once into a private working folder and verifies those byte snapshots around the second compilation. A replaced or truncated input ends the build as `.compileInputChanged`; the service never verifies one module while signing text compiled from another.
        """#)

        DocText(#"""
        `ProbeFrontend` reads the LLVM module printed for that compilation rather than trusting source syntax or machine code. Only code reachable from `tarwin_probe_entry` is judged. The front end proves reducible control flow, counted-loop bounds, scalar ranges, bounded stack and constant memory, whole-lane context access and the exact helper operations permitted at the declared hook. Inline assembly, target intrinsics, indirect calls, recursion, allocation, reference counting, atomics, vectors, floating point, integer-pointer conversion and unresolved symbols are outside the profile.
        """#)

        DocText(#"""
        `ProbeAnalysis` re-analyses the canonical postorder term evidence and enforces the worst-case instruction bound. This evidence is not authority by itself: the compile service binds a SHA-256 compile-input digest to the evidence prefix, hook family and identifier, architecture, train, hardening word, verified worst-case stack depth, ordered map shapes, entry offset and every native-code byte. The binding prevents one verified analysis from being paired with different text or compile facts inside the service. It does not replace kernel authentication.
        """#)

        DocText(#"""
        `ProbeLink` links the compiler's relocatable object itself. The image text begins with an architecture-correct entry veneer and the seven helper-vector stubs and the stack-protector failure stub, then contains only sections reached from the entry. Compiler frame checks are enabled rather than dropped: `__stack_chk_guard` resolves to the guard value in vector slot 7 below the text, while `__stack_chk_fail` reaches the vector-indirect failure stub. Padding is trap instructions, writable or thread-local sections are refused, absolute and load-address-dependent relocations are refused, and the architecture audit proves landing pads and, where the machine model requires it, return-address authentication from the emitted bytes rather than from flag names.
        """#)

        DocText("Canonical image and signature").docHeading(1).tocID("canonical-image-and-signature")

        DocText(#"""
        The canonical container is an ELF64 `ET_DYN` image with exactly one aligned read/execute text load, the `.text`, `.tarwin.probe` and `.shstrtab` sections in canonical order, canonical zero padding and no trailing bytes. There is no dynamic loader semantics, no writable probe state in the image and no executable zero-fill. The signed manifest carries the exact hook family and nonzero train-private hook-point identifier, target architecture, train, hardening word, worst-case cost and ordered fixed-capacity map shapes. The TPVF artifact is compile-service evidence beside the image, not a fourth signed section: the kernel-facing container carries only the bytes the kernel parses and executes, while verification evidence remains service input rather than run-time structure.
        """#)

        DocText(#"""
        Device-key authentication is a detached hybrid signature: the Ed25519 signature followed by the ML-DSA-65 signature, with no header or chain. Both halves sign the domain-separated input `Tarwin probe image v1`, a NUL separator, the exact image length and every immutable image byte. Private keys remain behind keyring or secure-element signing operations. The compile service never represents private key bytes as compiler data. `signProbeDeviceImageHybrid`, `compileAndSignVerifiedProbeArtifactHybrid` and `buildAndSignProbeWithHybridDeviceSigner` are the canonical custody path: one private operation receives the exact signing input and an output buffer of exactly the detached-signature size, so compile-service code cannot mix key generations or sign different messages in the two halves. Split Ed25519 and ML-DSA callbacks remain primitive-backend adapters only; both must answer the same input before their outputs are assembled. Signing success is not enough evidence for publication: the hybrid and split build operations verify the complete compile result against the backend's public halves before returning success, while the keyring adapter uses Tarwin's canonical `DeviceSigningKeyPair` validation, `copyDevicePublicKey` and one `signAsDevice` operation. A bad key reference, corrupted hybrid half or mismatched signing input is `.signatureInvalid`, not a signed artifact.
        """#)

        DocText(#"""
        `buildAndSignProbe` is the complete source-to-artifact operation: verify the module once, compile the same snapshotted source to native code, link it, write canonical evidence, bind that evidence to the exact bytes and compile facts, emit the canonical ELF and invoke the two signing operations. No partial success is published if evidence production, binding, image emission or either key operation fails. `verifyProbeSignedBuild` audits a complete compile-result tuple, including one reconstructed from independently stored output through `ProbeSignedBuild`'s public initializer: the image must be canonical, its embedded text and entry must exactly equal the convenience copy, the TPVF artifact must decode and reanalyze to the manifest cost under the manifest's hook and ordered maps, and the SHA-256 compile binding must recompute exactly before either cryptographic half is checked. A corrupted evidence artifact, convenience text copy or cost claim is therefore false even when the image signature itself is valid. `buildAndSignProbeWithKeyring` runs that complete check as part of its success contract before publication. `tarwin-probe-build --signed-output` is host and offline development evidence using a 32-byte seed whose only file-backed staging bytes move directly into a temporary keyring and are erased by its import boundary. Its signed output is not an ad-hoc pair of files: `writeProbeSignedBuildAttachWire`, `probeSignedBuildAttachWire` and `ProbeSignedBuild.attachWire` are the compiler-owned canonical representation consumed by `Probe.attach`, exactly the immutable image followed by the detached hybrid signature. Command-line outputs are written atomically after the complete signed in-memory result exists, so an I/O failure does not publish a truncated canonical image or partial detached signature.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host compilation proves the compiler, verifier, linker, canonical artifact and signing composition. It does not prove that a booted kernel has a compile service, a provisioned device key, an instruction meter or a hook site wired into production paths. Those are kernel-integration obligations. A signed image is also not proof of correct compilation in the mathematical sense; it is exact evidence binding under Tarwin's trusted compiler boundary. The kernel still parses only authenticated bytes, rechecks target, train, hardening, hook and map facts, and executes under the verified cost and sandbox.
        """#)
    }
}
