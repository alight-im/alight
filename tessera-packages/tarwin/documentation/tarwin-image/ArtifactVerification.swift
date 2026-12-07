import DocKit

/// Conceptual guide to the `tarwin-image` verification pipeline, including
/// independent signed-image inspection, boot-set verification and staged
/// emulator handoff evidence.
@DocPage(title: "Tarwin artifact verification pipeline", path: "tarwin/image/verification")
enum ArtifactVerificationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The verification pipeline is arranged so a release system can ask independent questions of an artifact instead of believing the tool that happened to produce it. Linking proves conversion and layout. Signing proves only that exact artifact bytes and evidence were bound together at signing time. Boot-configuration production proves canonical measured options under the intended signer policy. Composition proves archive membership and boot-set configuration shape. Boot signing binds the archive digest into a TSG1 envelope. Verification inspects the finished artifact with independent roots, revocations, trusted time and policy. Staging then produces an emulator handoff and proves the exact bytes it emitted are admissible boot evidence.
        """#)

        DocText("Link boundary").docHeading(1).tocID("link-boundary")

        DocText(#"""
        `tarwin-image-link` starts with an explicitly static ELF64 input. It rewrites a protected layout, consumes dynamic relocations, derives native loader records, canonicalizes section and note metadata and produces a deterministic image plus a manifest. A successful link is not authentication. It is producer evidence that no foreign dynamic loader contract, malformed memory geometry or unsigned metadata ambiguity survived conversion.
        """#)

        DocText(#"""
        `prepareImageSignature` is an artifact-production boundary rather than a raw note writer. Before note 2 is added it runs the same independent image proof for the caller's declared role, so a driver cannot be emitted as a signed kernel and kernel-foreign TLS, unwind or allocated native-binding storage cannot acquire a proof merely by passing through the signing tool.
        """#)

        DocText(#"""
        The same inspection powers validation. `inspectImageArtifact` on an unsigned image consumes the full ELF, notes, relocation, loader-record and role structure. On a signed image it first isolates the signature envelope, verifies the Ed25519 and ML-DSA-65 proofs against the leaf keys of the carried chain, then inspects the immutable bytes those proofs cover. There is no mode in which byte-level structure is skipped because a signature exists.
        """#)

        DocText(#"""
        Signed images then receive executable linkage validation, not merely TLD1 wire validation. Verification derives the zero-based page-rounded reservation extent through the loader's production placement requirement over the admitted PT_LOAD headers, including the process image window, and composes the loader-linking package's production `validateLinkImage` proof over the same immutable bytes: every decoded write is inside file-backed writable image memory, writes do not overlap across relocation tables, import and feature slots keep their required RELRO placement, authenticated-relocation operands name typed local entries, TLS references name the image's template and their slots remain RELRO at the same displacement, dispatch fields carry the immutable fallback word, and the GPU scalar agrees with `.tirgpu`. An honestly signed artifact whose TLS slot is only plain writable data therefore fails verification even though its signature and wire directory are valid. This depth is deliberately limited to signed executable evidence: the loader's type system correctly keeps an unsigned intermediate from being an `InspectedImage` signed process-image candidate, and verification does not forge one around that boundary.
        """#)

        DocText(#"""
        `.tirinit` receives the same independent treatment. Verification parses the versioned non-loaded table itself over the artifact's general ELF file/RVA correspondence, requires canonical `(priority, function index)` order and proves every record names its exact architecture-specific typed entry in file-backed executable content. The table must own distinct non-loaded bytes rather than overlap ELF control structures, notes or any load extent, and its unused image address must be zero as IMAGE-WIRE requires. Malformed framing, duplicate or reverse order, zero tags, reserved bytes and a record whose code does not carry the named tag all invalidate the artifact rather than leaving initializer failure for a later process load. The resulting report count is therefore evidence, not opaque metadata size.
        """#)

        DocText(#"""
        `.tirtrap` is validated to the same execution depth before an artifact is reported. Verification proves that the section is one read-only loaded table inside the image owning bytes distinct from ELF control structures, notes and foreign load classes, parses its exact count-prefixed entries, requires strictly increasing offsets and zero padding, and checks that every entry names the architecture's exact trap-instruction encoding in file-backed executable bytes. A malformed table or a target that is merely nearby executable data invalidates the artifact; the report's `trap-entries` count is the same table shape the loader's registration cursor validates, not a second interpretation invented for release tooling.
        """#)

        DocText(#"""
        Native exports are validated as a contract, not merely as an ELF dynamic-symbol container. Verification requires the `.dynsym`/`.dynstr` pair to be exactly paired and owned either as non-loaded metadata or read-only image content, requires the first zero symbol and global default-visibility defined symbols, proves every function export is a typed landing pad of the artifact's architecture, proves every object export lies inside process-wide `.rodata`, `.data.rel.ro`, `.data` or `.bss` storage, and rejects duplicate exact names. The kernel role has no native export interface, so honestly restamping an exporting framework as a kernel does not make the pair admissible kernel evidence. The report's `exports` count is therefore the same export surface the pinned index can bind, not the byte length of opaque metadata.
        """#)

        DocText(#"""
        System-executable entries are startup-ABI evidence, not arbitrary ELF entry addresses. Producer and verifier both prove that the entry is `_tarwin_process_start`'s fixed type tag on the architecture's exact local landing pad in file-backed executable bytes. The linker refuses to emit a system executable without that pad, and independent verification refuses an honestly restamped artifact whose tag is corrupted. This does not create a thread or prove final protections; it closes the artifact half early so process creation never inherits a signed executable whose first instruction cannot be the section 11.2 startup contract.
        """#)

        DocText(#"""
        Unwind machinery is validated as one paired structure rather than as two opportunistically named sections. `.eh_frame_hdr` and `.eh_frame` are optional only together; a present pair must own distinct read-only loaded bytes, the frame section must decode as length-prefixed records with version-1 CIEs and backward-linked FDEs, and the header must use defined GNU exception-header encodings, decode exactly to its end and carry non-decreasing initial-location keys. Verification then applies the registration consumer's semantic depth: CFI instruction streams must decode completely with advancing locations inside the containing function range, aarch64 frames must carry their signed augmentation, resolvable personality targets must be executable, resolvable LSDA references must name a valid landing/action/type/filter table, executable search keys must name executable memory, every resolvable FDE target must be the start of a real frame record, and the indexed rows must cover every validated frame record exactly once. Half a pair, malformed records, dangling CIE links, undefined encodings, trailing bytes, unsorted keys, duplicated or incomplete index coverage, or a search row pointing beside the frame evidence are not image evidence.
        """#)

        DocText("Authentication boundary").docHeading(1).tocID("authentication-boundary")

        DocText(#"""
        Self-contained signature proof and installation authentication are separate facts. An artifact can carry a mathematically valid chain and still be unusable because no enrolled root issued it, a certificate in the chain is revoked, the trusted time is outside certificate validity, the signer class cannot occupy the target boot-set slot or train and CPU evidence does not admit the artifact. `verifyImageArtifact` composes these checks only when the caller supplies independent evidence.
        """#)

        DocText(#"""
        For a kernel image this includes the native kernel-image authentication contract: exact loaded-extent census, certificate-chain and signature validation, build identity, image role, train and TIR version facts, target and scalable-vector constraints. The boot kernel member boundary independently requires the exact kernel role and kernel-profile section inventory before hybrid authentication, so a correctly signed driver at the kernel path is malformed kernel evidence rather than a near miss. Non-kernel members use the native non-kernel authentication contract appropriate to their role. Verification does not flatten these into a generic “signed file” result because boot evidence is role-specific.
        """#)

        DocText(#"""
        `admitNativeImageForExecution` is the next validation boundary after cryptographic authentication. It keeps artifact structure, role and finalization exact, then invokes the loader's production admission once against independent evidence: current train, canonical train revocations and trusted time, architecture-baseline support, canonical trusted CPU features, process scalable-vector scale, authorized entitlement policy, and installation-kind/device-key/developer-mode context. A `.refused` result preserves the loader's exact cause, including delivery-unit expiry, other-train construction, unsupported CPU features, vector-scale mismatch, signature refusal and unauthorized entitlements. An `.admitted` result carries the signed entitlement mask the loader derives; it deliberately does not turn a signer-class label into execution authority.
        """#)

        DocText(#"""
        Section 7.2 also has the judge-once shape a kernel needs. `admitNativeImageForSharedExecution` applies the same authentication, train, CPU, entitlement and installation evidence without naming a process scale. Its success token pins the admitted byte snapshot and loader inspection, derives the same signed entitlement mask as immutable evidence, and answers each later process scale through `processScaleRefusal` with the exact `TVISA-RT-0002` result. `admissionForProcessScale` composes that answer into the same admitted-or-refused shape a one-shot caller uses, still without repeating cryptographic or machine-independent admission. This keeps the reusable half reusable without weakening the process-local half or reauthenticating mutable bytes for every process.
        """#)

        DocText("Boot-set verification").docHeading(1).tocID("boot-set-verification")

        DocText(#"""
        A boot set is a TIRA archive whose fixed members and policy drivers are named by an authenticated inventory and a canonical TSSC configuration. `verifyBootSetArtifact` authenticates the inventory and configuration before member validation, proves canonical image equivalence where the composition format requires it, checks debug-option coherence and then verifies every required member. Native-image refusals preserve tarboot's deterministic BO-034 order: init, the DeviceKit manager, LibTessera and then boot-device drivers in boot order, with the kernel receiving the stricter measured-kernel rules. The kernel must carry the exact inventory digest bound by the inventory authenticator; init, devicekit, libtessera and each driver must satisfy their required native-image roles. Every member must also be unfinalized: note 6 can be valid image evidence in the device finalization flow, but section 6.3 does not admit finalized native code as boot-set content.
        """#)

        DocText(#"""
        LibTessera has one additional boot-set contract because the fixed archive path, not a byte inside the image, establishes that this system framework is the system-call implementation. After role verification, boot-set verification requires exactly one nonzero executable PT_LOAD whose memory extent lies inside the image reservation. This is the zero-based form of the interval every process will register under section 10.1. A framework that is otherwise signed and well formed but has no executable interval, no executable bytes or competing executable segments cannot be boot-set evidence for LibTessera; the failure is reported before process creation rather than as an unbootable verified archive.
        """#)

        DocText(#"""
        Optional machine evidence closes the section 6.3 question archive bytes cannot answer by themselves. `BootSetMachineEvidence` supplies the current train, the architecture-baseline answer, the canonical trusted CPU-feature intersection and the fixed process scalable-vector scale tarboot is being modelled at. With it, verification applies tarboot's signed-native structural boundary plus its own target-feature and scalable-vector admission primitives to init, the DeviceKit manager, LibTessera and the drivers in deterministic order, then applies the stricter exact-train kernel half of measured-kernel installation. A failure preserves the same refusal evidence the boot consumer would produce, so unsigned bring-up artifacts remain ordinary artifact evidence but are not production machine-admission evidence. It does not install, relocate, measure or infer host CPU facts; it proves whether this archive's native members are native code for one independently described device target.
        """#)

        DocText(#"""
        Protected boot evidence is a separate optional closure. `BootSetBootAdmissionEvidence` supplies the protected selection tarboot already made and the monotonic anti-rollback floor read from the TPM or secure element, with an explicit unavailable-floor case when that protected read fails; artifact bytes cannot supply either fact. Verification then composes tarboot's exact `admitBootConfiguration` boundary, so equality with the floor is admitted, a lower security version is exact rollback evidence, a configuration for another slot is exact slot-mismatch evidence and uncertain protected persistence never becomes authority. Without that input the verifier reports the configuration's slot and security version as artifact facts but does not claim that the device boot context admitted them.
        """#)

        DocText(#"""
        Device-tree overlays are part of that inventory proof. Verification carries their authenticated payload extents in canonical application order, and boot-set report mode publishes those extents as stable key/value evidence. Automation can therefore compare exactly what a boot chain will merge without opening or reinterpreting the archive through a second, unauthenticated path scan.
        """#)

        DocText(#"""
        A detached TSG1 envelope is verified over the archive digest. The envelope can add chain and time evidence, but it cannot make archive bytes optional or substitute signer identity for member structure. The verification report distinguishes archive validation, signature proof and authentication rejection so callers do not accidentally treat unrelated failure causes as interchangeable.
        """#)

        DocText("Command surface").docHeading(1).tocID("command-surface")

        DocText(#"""
        `tarwin-image-verify` has a deliberately small stable interface. Single-image mode takes the artifact and explicit `--role` when needed. Boot-set mode takes the archive, optional detached signature, trust roots, revocations, trusted time and driver signer policy. `--authenticate` is the boundary between structural/proof validation and installation authentication; absent `--authenticate`, the command does not claim enrollment evidence it was not given. `--execute` is the stronger single-image boundary. It includes authentication and then runs the loader's production execution admission, but only when every fact section 7.2 treats as independent evidence is explicit: current train, architecture-baseline support, canonical trusted CPU-feature wire bytes, process scalable-vector scale, canonical entitlement-policy bytes, installation kind, device-key provenance and developer mode. `--execute-shared` uses the same independent machine facts but intentionally has no process-scale argument; it proves the judge-once machine-independent half and reports the scale question as deferred rather than silently ignoring one. The command never guesses those facts from the artifact, host operating system or current clock. `--finalization-evidence` supplies the independently established TVISA-input and finalizer-build hashes in hexadecimal; verification then refuses both unfinalized images and finalized images whose note 6 disagrees. Boot-set mode does not take single-image finalization, entitlement or installation options because those questions belong to image production or execution admission rather than archive parsing. Its `--machine-admission` mode is separate and explicit: it requires the current train, architecture-baseline answer, canonical trusted CPU-feature wire bytes and process vector scale as independent inputs, then reports `machine-admission=target-admitted` only after every member passes the tarboot-equivalent target evidence. `--boot-admission` is likewise all-or-nothing protected-state evidence: it requires `--selected-slot` and `--security-floor` as either a decimal floor or the explicit word `unavailable`, then reports `boot-admission=admitted` only after tarboot's exact slot and anti-rollback admission succeeds. An unavailable floor is exact failure evidence rather than an omitted question. Without those flags the verifier reports the corresponding admission as not requested rather than silently using host CPU, slot-store or TPM evidence. `tarwin-image-finalize` is the matching producer command: it writes a reproducible unsigned finalized artifact before signing and never performs signature or trust enrollment itself.
        """#)

        DocText(#"""
        Reports are stable key/value lines so release automation can compare outcomes without scraping prose. In addition to role, notes, entry and segment census, the report carries `image-extent-bytes` and `load-alignment`, the exact zero-based PT_LOAD reservation geometry recomputed from verified image bytes, plus the validated initializer, trap-entry and native-export counts rather than reducing those tables to opaque section sizes. Signed executable artifacts also report `linkage-validation=signed-write-set-proven` and the decoded `linkage-writes` count; unsigned interchange artifacts report the linkage boundary as not applicable rather than implying a proof their type cannot carry. Boot-set member lines carry the same counts and linkage evidence under their member prefixes. Successful execution admission adds `execution-admission=admitted` and the exact hexadecimal signed entitlement mask; shared execution instead reports `execution-admission=shared-admitted` with `execution-process-scale=deferred`. Execution refusal is a nonzero command failure carrying the loader cause because a refused image is not executable evidence. Boot-set machine refusal is likewise a typed command failure naming the member and exact tarboot-equivalent machine-admission boundary, while boot-context refusal carries tarboot's exact rollback, slot-mismatch or selection-unavailable outcome. These are evidence reports, not success theatre: unsigned bring-up is represented as unsigned, verification without authentication is represented distinctly from authenticated verification, and failure exits nonzero. This matters because release decisions must consume typed evidence rather than infer meaning from command output text.
        """#)

        DocText("Staged boot evidence").docHeading(1).tocID("staged-boot-evidence")

        DocText(#"""
        `tarwin-image-stage` is host-side emulator evidence, not a claim of physical firmware boot. It derives a synthetic but structurally explicit memory map, chooses exact kernel placement, emits kernel bytes, boot-set bytes, boot-information block and memory-map bytes, then re-reads the emitted handoff through TarwinBoot's deep ownership admission. On device-tree platforms it canonicalizes the platform tree and merges the verified overlay extents through tarboot's own overlay operation before sizing that handoff. The result is useful precisely because the bytes fed to the emulator are the bytes admitted by the proof.
        """#)

        DocText(#"""
        The staging boundary therefore complements rather than replaces boot-set verification. Verification says what the archive is and whether installation evidence admits it. Staging says one exact physical arrangement of that archive is coherent handoff evidence. Physical firmware acceptance, hardware entropy and platform boot policy remain outside the package's evidence claim.
        """#)

        DocText("Failure philosophy").docHeading(1).tocID("failure-philosophy")

        DocText(#"""
        The pipeline fails closed at type boundaries. Bad ELF bytes do not become an unsigned native-image candidate. A candidate with an invalid signature proof does not become an authenticated candidate. A boot set with an invalid member does not produce partial boot-set validation. A handoff with unreadable firmware backing or overlapping ownership extents does not become a bootable handoff because the kernel bytes themselves are valid.
        """#)

        DocText(#"""
        This separation is what makes independent verification meaningful. Each artifact either proves its next boundary or stops there with a precise rejection. No layer repairs bytes, guesses absent policy or silently downgrades authentication to structural success.
        """#)
    }
}
