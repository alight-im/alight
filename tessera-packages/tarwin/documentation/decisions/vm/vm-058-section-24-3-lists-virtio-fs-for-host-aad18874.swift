import DocKit

/// DocKit conversion of `VM-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-058 — Section 24.3 lists virtio-fs for \"host folders the user granted through the picker\" and…", path: "tarwin/decisions/vm/vm-058-section-24-3-lists-virtio-fs-for-host-aad18874")
enum DecisionVM058Section243ListsVirtioFsAAD18874 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 24.3 lists virtio-fs for "host folders the user granted through the picker" and says nothing of how a folder is served or what the guest may reach of it. tvmm serves a folder itself: `TvmmFolderService` (`tvmm/Sources/TVMM/FolderService.swift`) is a FUSE 7.34 server over a `TvmmFolderVolume`, and the KVM-hosted machine gives each folder of `HostMachineConfiguration.folders` a virtio-fs device in the slots after its disks (`tvmm run --share <tag>=<dir>`, `--share-ro` for one the guest only reads). The guest names a file by a node number the service gave it and a single name component beneath it; a name that is empty, `.`, `..`, or holds a separator or a NUL is refused before the volume sees it, and the Linux volume (`TVMMLinux/FolderGrant.swift`) reaches files only through descriptors of files already found beneath the folder (`O_PATH`, `openat` with `O_NOFOLLOW`), so no link the folder holds is followed on the host: a link is text for the guest to resolve where the guest is. Every file is shown as owned by the grant's owner (root by default) and the owner cannot be changed, since a grant is of the folder to the machine and carries no host identity into it; device nodes cannot be made and are shown without a device number. A read-only grant refuses every change with `EROFS`. Nodes and handles are bounded tables (the Linux volume sizes them from the process's descriptor limit, which it raises to its hard limit) and a request's cost does not depend on what the guest holds. Extended attributes, locks and READDIRPLUS are answered `ENOSYS`. The transport now advertises what it takes: `max_pages` 120 and `max_write` of as many pages, so the largest WRITE and READ fit its 128-descriptor, 1 MiB chain bounds (it advertised 1 MiB and 256 pages and refused both), and it accepts the longer INIT message of drivers past 7.35, reading its first sixteen bytes. Not done: the DAX window on this machine (the device model has it; the machine does not map file pages into the guest), and snapshots of a machine with a folder (the device has no stopped state, so the snapshot is refused and `tvmm run` refuses `--share` with `--snapshots`): what the guest holds of a folder is files of the host's, which a snapshot does not hold.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1923, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
