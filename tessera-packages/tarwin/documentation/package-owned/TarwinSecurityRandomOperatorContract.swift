import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-security/random/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Tarwin random", path: "tarwin/security/random/operator-contract")
enum TarwinSecurityRandomOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        `KernelRandom` combines the 64-byte protected TBIB boot seed, a freshly
        collected 32-byte checked hardware sample, policy and current epoch with
        domain-separated BLAKE3 derive_key. Its ChaCha20 generator uses a fresh key
        for each block: the first half replaces the key, only the second supplies
        output. The output is the continuous concatenation of those second halves, so
        a partially consumed block is kept until its remaining bytes are delivered;
        output never depends on how callers split their fills. Do not copy generator
        storage, log seeds or expose its state.

        When the seed comes from tarwin-boot's exact-once ownership transfer, construct
        the generator with
        `KernelRandom.establish(policy:consumingBootSeed:hardware:source:generation:)`.
        That operation transcribes the seed words in their transferred byte order, erases
        the supplied owner before construction and erases its temporary byte copy on
        every path. A refused construction consumes the seed too: the boot has failed
        rather than earned a retry with the same machine secret. The zero owner left
        behind is refused, so consumption cannot seed a weak replacement generator.
        `KernelRandom.withConsumedBootSeedBytes` is the same ownership boundary for a
        machine composition whose construction is larger than the core generator: the
        owner is erased before the composition validates or collects anything, while
        the one transcribed byte copy exists only inside the consuming operation. The
        hosted machine's `HostedKernelRandom.establish` uses that boundary, so a
        missing entropy source, invalid generation-page request or refused policy is
        terminal boot failure rather than a retryable seed presentation.

        The platform serializes all access, calls `reseed` with new checked samples
        throughout operation (before the per-sample budget of 32,768 output blocks
        is exhausted), and supplies an independently trusted generation
        on each request. A restore must update that generation before any guest
        CPU resumes. Nil, or a changed generation, disables output until successful
        reseed. Never classify a snapshot-capable VM as physical. Debug QEMU
        may use swtpm with a trusted rotating VM-generation witness or an
        independently enforced non-restorable launch. Only the latter may pass
        `fixedDebugQEMU` from the validated debug TBIB. It contributes no
        entropy. A fixed generator cannot switch ID or mode, even by reseeding.
        Certified mode never accepts a fixed generation or credits swtpm or virtio-rng.

        Hardware entropy collection is portable rather than reimplemented by each
        architecture. `fillHardwareEntropyWords` bounds every attempt count, applies
        the continuous repetition health test across samples, and returns either a
        complete word vector or volatile-zeroed storage; `fillHardwareEntropySample32`
        uses it for the generator's canonical 32-byte sample as four little-endian
        words. A transiently busy source may be retried within the caller's budget,
        while a repeated word or source failure is latched for the source's life.
        `SecureElementHardwareEntropy` is the secure-element form of the same sample
        contract: one bounded entropy command supplies exactly 32 bytes, its words
        join the same continuous health test, and command, transport or entropy
        failure closes the source rather than being retried as transient.

        `TarwinArchEntropy` adapts each architecture's hardware source to that same
        collector rather than giving each machine composition its own retry, health or
        byte-order policy. On aarch64 it preserves the exact word/busy/failure outcome
        of FEAT_RNG or the TRNG firmware interface; on x64 it exposes one RDSEED
        attempt as word or transient busy only after machine-wide feature evidence;
        on rv64 it assembles four sixteen-bit Zkr samples into one little-endian word,
        keeps already drawn partial samples across BIST/WAIT, bounds one word draw at
        four CSR polls, volatile-erases incomplete material and latches DEAD or
        malformed evidence as terminal. The architectural construction leaves exist
        only in kernel images; portable tests drive the same adapters with model
        sources.

        Use `word(generation:)` as the input to the W1 placement sampler. This
        library does not detect hardware, furnish a generation witness or schedule
        the entropy service. Without those platform contracts it does not authorize
        live placement.

        The native private Random.fill call takes one user address for a 32-byte
        seed. It returns the matching 128-bit generation in the two scalar results
        (zero only for physical hardware) after fault-checked copy-out. The public
        backend fills arbitrary buffers from private per-thread state; its coherent
        epoch reader is supplied by the platform. An output buffer may be used only
        after success. The provider does not install exception vectors or TLS.

        `RandomGenerationPageWriter` is the kernel end of the shared machine-
        generation page. It occupies one naturally aligned 4 KiB or 16 KiB page and
        publishes four atomic words — sequence, version and the generation's low and
        high identity words — read-only to every process. A restore invalidates the
        page before new entropy exists and publishes only when the replacement
        identity is known, so the entire uncertain interval reads as no generation.
        `RandomGenerationPageReader` is the bounded coherent reader used to test the
        contract and to implement user-side access. Publication and invalidation are
        fixed-size sequences of atomic word operations, and one read is bounded by
        the fixed retry count independent of generation value, publication history or
        process count. `RandomGenerationPageReader.address` is the canonical
        placement calculation: the page follows the time page in the shared region
        at the top of a 47-bit or 56-bit user range, by the active 4 KiB or 16 KiB
        page size. Neither installs the shared page in an address space; the
        platform owns allocation, pinning, mappings and the trusted restore
        transition.

        TarwinProcessKeys issues exactly one five-pair AArch64 PAC bank to a child
        with a pinned initial map before it runs. Reserve the child/root *before*
        signing the imports. Hold the tree/task locks and RNG lock during creation.
        Provide ten aligned words of exclusive kernel memory, never user-, dump- or
        DMA-accessible. A sibling, different root or disabled return gate cannot
        borrow the bank. Only IA is available during private import signing; the
        full bank is available for a runnable thread at its final return gate.
        Both borrows read a trusted live generation under the platform's exclusive
        restore/task gate. A missing or changed generation permanently retires the
        bank, even if the old ID reappears or the RNG is reseeded. On a known
        rotation, retire all affected banks under that gate before any CPU can use
        old keys; retire those children rather than rekeying them in place. The
        provider cannot detect a restore while a key callback or guest is running.
        The trusted leaf must not retain or log either view. The platform owns
        architectural installation/restoration and clearing any transient state.

        A generated bank whose ten words are all zero is refused before the process is
        claimed: the architecture cannot distinguish that bank from missing key
        installation, so using it as process key material would fail closed only after
        the child had already been issued keys. The practical probability of random
        zero key material is negligible; the check exists so malformed or fixed entropy
        cannot silently create a permanent unusable process.

        At the final user-return transition `ArmProcessKeys.bindUserFrame` is the
        canonical binding operation. It repeats the owning-process, pinned-root,
        runnable-thread, dispatch-gate and live-generation proofs, then writes only the
        pinned bank's kernel address into the frame's process-key word through the
        architecture binding primitive. The frame never receives key material. Wrong
        ownership, unavailable restore evidence, an invalid frame shape or an all-zero
        bank writes nothing; a missing or changed generation retires the bank.

        ArmProcessKeySigner is the loader-facing use of that IA borrow: it implements
        TarwinLoader's StoragePointerSigner for one pinned process load, rechecking
        the owning process, root, job gate and live generation for every pointer. The
        architecture leaf is only a C primitive over the lent IA pair; the security
        ports package supplies `tarwin_security_aarch64_sign_process_ia`, which masks
        interrupts, installs process IA, executes PACIA, restores kernel IA and erases
        transient key copies before returning. The signer neither copies the bank nor
        authorizes the image, its relocations or the process launch.

        After all CPUs and readers retire the child, consume the owner to scrub the
        bank with volatile stores before releasing the backing. This package neither
        supplies entropy provenance nor authorizes a launch or a user return.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
