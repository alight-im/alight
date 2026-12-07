import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/trfs/hosted/trfs-hosted/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Hosted TRFS mount and shared folders (H4)", path: "tarwin/validation/hosted-trfs-mount-shared-folders")
enum HostedTRFSValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The hosted mount for Tessera.app (TarwinHosted.md HS-011, piece H4). The
        Tarwin I/O piece owns the rest of `trfs/`; this package only uses TRFS's
        public API.

        - `TRFSHosted`: `HostedTrfsDisk.openData` mounts the data volume from
          `<Disks>/<name>.trfs`. A missing image is created sparse and formatted
          with `formatBlank()` at a private staging name in the same directory,
          then published with an atomic no-replace rename and a directory sync;
          a loser of a first-start race joins the winner's volume, and a stale
          staging image is reclaimed only while its creator's lock is provably
          gone, so an interrupted creation never leaves a partial final image.
          An existing image is only mounted and never reformatted, so a damaged
          disk fails instead of losing data.
          Volume names admitted by `imagePath` are exact file-name components under
          the byte grammar of one TRFS name, bounded so the fixed `.trfs` extension
          still fits one host file-name component: empty or overlong names, `.`, `..`,
          slashes and control bytes are refused before a host path is constructed, so
          a label can never choose bytes outside `<Disks>` or change meaning at the
          host C-string boundary.
          `openSystem` mounts the signed system volume read-only through
          `mountSystem(bootSetRoot:measure:)` and fails closed. Each live volume
          has its own 4096-byte scratch page, and `withVolume` serializes access.
          A new data image also carries the hosted block layer's one-block
          crash-atomic write unit. Its clean journal sidecar is published no-replace
          immediately before the image; a crash that strands it without an image is
          reclaimed by the next creator because no volume can be using it. The TRFS
          media adapter publishes each one-block anchor through the unit; an older
          image without that unit keeps the write-and-flush durable-anchor rule.
          TRFS's advisory discards, including
          the once-a-boot swap-extent discard, reach the file-backed block device
          rather than stopping at the media adapter.
          `HostedBlockSectorMedia` exposes the same image as 4096-byte sectors for
          removable storage: `SectorVolumeMedia` turns those sectors into the
          byte-range medium FAT and exFAT mount, including exact partial-sector
          merges and the hosted full-sync flush. `HostedRemovableServer.fat` and
          `.exFat` mount such an image before constructing its A.5 ring server;
          malformed media constructs no server rather than answering a request from
          a partial mount. `HostedRemovableProbe` scans the image as a whole medium,
          an MBR disk or an authenticated GPT, in disk order. A valid primary GPT is
          authoritative; a damaged primary copy is recovered through the exactly
          placed authenticated backup header and entry array.
          `HostedRemovableServer.mount` mounts either the first valid FAT or exFAT
          range or, through its `volume:` form, exactly one previously probed range.
          The exact form re-authenticates source entry, offset, length and format
          against the live table, so a composition can start one server per chosen
          partition without a shifted table silently mounting different bytes. A
          malformed or overlapping table never falls through to interpreting its
          bytes as a whole-disk file system, and a malformed candidate constructs no
          partial server before a later valid partition is tried.
          `HostedRemovableServer.mountEach` is the batch launch boundary: it scans
          once, validates each candidate before allocating that volume's fresh ring
          pair, gives the composition each fully constructed server in disk order and
          reports exactly which candidates were refused by validation, epoch choice,
          ring allocation or the start handoff. One failure does not suppress later
          partitions, and a declined start consumes the server rather than leaving a
          half-launched endpoint outside composition ownership.
          `HostedRemovableHotplug` is the serialized medium-incarnation supervisor
          above that batch boundary. Attach starts every volume with a fresh nonzero
          epoch the supervisor has never used; a repeated or zero epoch refuses that
          volume before ring allocation. A medium-change event stops every accepted
          server in reverse start order before the first read of the new scan, even
          when the bytes appear unchanged, and removal cannot stop one twice. A
          malformed scan still owns the medium until change or removal, so a second
          attach cannot double-mount it. The composition's start hook takes ownership
          of each fully constructed server and its stop hook synchronously withdraws
          the mount before the bytes are scanned or another device object is admitted.
          `HostedRemovableServerWorker` is the in-process server execution primitive
          that satisfies that contract on the hosted system: construction moves the
          noncopyable server onto one dedicated worker thread, ring-arrival
          notifications wake it without a lost-wake race, share and peer-signal
          callbacks run only on that thread, and `stop()` is an idempotent
          synchronous withdrawal. Once stop returns the worker thread has exited and
          the server value is destroyed, so a medium-change or removal hook can
          guarantee that this incarnation never touches the medium again. The worker
          is one server incarnation only; replacement media receive a fresh worker,
          fresh rings and a fresh epoch rather than reusing its state. Its separate
          eject withdrawal drains requests already committed to the FIFO ring before
          synchronizing the volume on that same worker thread; the caller owns the
          admission-closing and reply-consumption boundary, while `stop()` remains
          the unsynchronized surprise-removal path.
          `HostedRemovableInProcess` composes those primitives for hosted tools and
          composition tests: every accepted volume receives fresh stable ring memory
          and client endpoints, its server moves onto one worker, ring access is
          serialized with hotplug teardown, and replacement media never reuse memory,
          endpoints, ordinals or epochs. A worker whose server protocol ends is a
          terminal mount, not a silent ring: client pushes and pops refuse it, and
          withdrawal (explicitly or on the first later client access) releases its
          ring allocation exactly once and removes the exact launch from hotplug
          ownership before any later medium change or removal. Administrative eject
          is exact rather than a timed close: composition tracks successful pushes
          and consumed replies, refuses to begin while one is unanswered, closes
          admission under the same serialization, drains anything already committed
          to the worker's FIFO ring, synchronizes the volume on the worker thread
          and only then withdraws the launch. A failed sync remains terminal and is
          reported distinctly. This remains an in-process primitive, not
          multi-process kernel composition; the product still owns endpoint handoff,
          Memory shares and ring notification policy.
        - `TarwinHostFolder`: a Mac folder the user picked, served as an A.5
          (`TarwinFsWire`) volume. `HostFolderGrant` keeps the picker's
          security-scoped bookmark; `HostFolderVolume` walks every path from the
          granted folder one component at a time with `O_NOFOLLOW` and refuses `.`,
          `..` and `/` in names, so requests never leave the folder. Symbolic links
          are exposed as metadata-only link nodes: the server can read or remove the
          link object but never opens or follows its target. Read-only grants refuse
          every change. `HostFolderServer` is the
          ring loop, with the same contract as `ReadOnlyServer`.
        - Server-originated watching (ST-078): on macOS `HostFolderWatcher` runs an
          FSEvents stream over the granted tree — its path recovered from the
          granted descriptor with `F_GETPATH`, so a folder handed over XPC is
          watched exactly like one opened by name. The server holds one parked
          long-poll `watch` request while the tree is unchanged and answers it,
          immediately or when a change batch arrives, with the one overflow record:
          the host does not supply an ordering the wire could carry, so the volume's
          watches rescan, and no change is ever dropped or invented because the
          coalesced pending state is cleared only when the record is written.
          Ordinary requests are answered while the watch is parked. Each batch also
          writes one byte to a nonblocking pipe; `HostFolderVolume.watchWakeupFD`
          is the read end, and the driving process polls it beside the ring's wait
          and steps the server when it reads bytes, so a parked watch completes
          promptly rather than waiting for unrelated traffic. The pipe is a latency
          hint only; correctness never depends on it. On Linux the watcher is a
          recursive inotify tree: one open descriptor and one watch per reachable
          directory, installed before the directory is scanned; creations and moves
          are integrated before their overflow batch can be served, moves inside the
          tree keep their watches, moves out and removals retire them, and a kernel
          queue overflow reconciles the watched set with the granted tree. Where the
          host cannot watch the folder the volume answers `unsupported` once,
          exactly what the wire reserves for a server with nothing outside the
          kernel's mediation to report.
        - Shared-folder scale behavior: node numbers live in a table indexed by
          parent and child, so removing or renaming one subtree — including the
          node-table half of an exchange — visits that subtree rather than every
          node the volume ever minted, and a node is in the table exactly when
          its ancestors are. Enumeration reads the host directory once and
          answers later offset steps from the cached sorted listing; the wire's
          offset-indexed enumeration carries no snapshot isolation across steps,
          so a cached listing is exactly as truthful as a fresh scan provided it
          is dropped at every signal the host supplies. Server-originated
          mutations drop the affected directory's entry eagerly, and the
          watcher's batch count advancing — never consumed by this validation —
          drops it for any outside change; a batch arriving during the scan
          itself poisons it, so the answer is served but nothing cached. Where
          the host cannot watch the folder there is no truthful invalidation and
          every step scans. `HostFolderScaleTests` counts host directory scans
          and table entries visited: a full pass over 1,500 names scans once,
          an unchanged pass scans never, a server-made creation is served at the
          very next step, an outside change reaches enumeration through the
          batch count, and a rename or remove in an 800-node table visits only
          the subtree it changes.
        - Shared-folder handoff (agreed with H1 and H7): Tessera.app keeps the
          bookmark, opens the folder (`HostFolderGrant.directoryFD()`) and sends the
          descriptor over XPC to `Tarwind.shareFolder(name:directoryFD:readOnly:)`;
          tarwind serves it with `HostFolderVolume(directoryFD:readOnly:)`, which owns
          the descriptor it is given.

        Beyond the read-only request set: `write` consumes the exact input share,
        reports the consumed byte count and treats offset `UInt64.max` as an
        `O_APPEND` server-side append; `create` takes the name as input and the kind
        in `offset` (1 file, 2 directory) and returns the node; `remove` takes the
        name; `rename` takes `old 0x00 new` from directory `node` to directory
        `other`, with the host's atomic no-replace and exchange operations where its
        backing filesystem has them and an unsupported answer where it does not;
        `symbolicLink` takes `name 0x00 target` (a target of at most 4,096
        bytes) and returns the new node; `readLink` returns exact link contents and
        `.noSpace` without a prefix when the output share is too small;
        `setAttributes` sets the size to `offset`; `statFileSystem` returns the fixed
        64-byte `FsVolumeStatistics` payload in host allocation units. Allocation
        zeroing keeps the size on both hosts; Linux uses `fallocate` for
        preallocation, exact hole punching and zeroing, while macOS uses `F_PUNCHHOLE`
        for a hole exactly aligned to the host filesystem's blocks and answers
        unsupported for preallocation or an unaligned punch rather than changing bytes
        outside the request. Run only filtered tests here.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
