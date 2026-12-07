import DocKit

/// DocKit conversion of `VM-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-060 — Section 24.3 gives virtio-fs \"DAX windows\" and says nothing of where a window is in the…", path: "tarwin/decisions/vm/vm-060-section-24-3-gives-virtio-fs-dax-windows-994f07f2")
enum DecisionVM060Section243GivesVirtioFs994F07F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.3 gives virtio-fs "DAX windows" and says nothing of where a window is in the guest or what the host does for one. On the KVM-hosted machine (`tvmm/Sources/TVMMLinux/HostMachine.swift`, `FolderGrant.swift`) every folder's device has a window, 256 MiB unless the configuration says otherwise (`HostMachineFolder.windowBytes`, a multiple of 2 MiB, 0 for none; `tvmm run --share-window-mib`). The window is shared-memory region 0 of the device in a BAR of its own, BAR 2, 64-bit and prefetchable (`VirtioSharedMemoryRegion(window: true)`, `tvmm/Sources/TVMM/PCIFunction.swift`); a region not so marked stays in BAR 0 beside the transport's registers, as before. The bridge forwards a second, 64-bit window for such BARs (`VirtioPCIBridge(aperture:window:)`), on this machine the last 32 GiB below 1 TiB (guest RAM may reach up to it), named in the bridge's ACPI resources only when a folder has a window. Behind the window is a host memory object of the window's size, mapped into the guest wherever the guest places the BAR while the function decodes memory (`VirtioPCIBackend.sharedMemoryPlaced`, `FileSystemHost.daxWindowPlaced`) and unmapped otherwise. FUSE_SETUPMAPPING and FUSE_REMOVEMAPPING change the device's extent list as before; the host then shows exactly the ranges whose translation changed (`DaxWindow.changes`, `tvmm/Sources/TVMM/Dax.swift`): the file's pages in place of the object's (`TvmmHostGate.show`, on KVM a fixed mapping of the file over the object's pages, which the host kernel carries into the guest), or zero-filled memory again (`showNothing`). An extent mapped for writing is shared with the file; one mapped for reading only is a private view, so a guest write through it reaches neither the file nor any other guest. A file is opened once per folder for all its mappings, for writing when the folder allows, and closed when its last range is unshown; a transport reset, a new FUSE session and DESTROY show nothing in the whole window. A mapping may reach past the file's end (Linux maps whole 2 MiB ranges whatever the file's size), so the device reports every file as mappable to any offset; a guest that touches a page of a mapping beyond the host file's end is not served and ends its own run with a host error. INIT offers FUSE_MAP_ALIGNMENT with 4 KiB. A host whose gate cannot show files (`showsFiles`, the VMX monitor gate) composes the folder device without a window.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A Linux guest's virtio-pci driver claims every BAR its transport structures name, and its virtio-fs driver then claims the window's range for itself and takes it as device memory: a window in the BAR of the registers cannot be claimed and one off a 2 MiB boundary cannot be taken, so `mount -o dax` fails on the BAR-0 form. A BAR of hundreds of megabytes per folder does not fit the 255 MiB window below 4 GiB, hence the 64-bit window, and the guest only places BARs there when the bridge's resources name it. Showing only what changed keeps the mappings a guest is using untouched while it sets up others, and costs one host mapping per request whatever the window holds. A private view for read-only extents enforces the mapping's permission without making a stray guest write fatal. Verified with a Linux 6.8 guest mounting a writable and a read-only folder with `-o dax` (`linuxGuestReadsAndWritesFolderFilesThroughDaxWindows`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1925, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
