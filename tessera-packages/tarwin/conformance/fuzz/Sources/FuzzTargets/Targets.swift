import BlockFuzz
import FileSystemFuzz
import FirmwareFuzz
import FuzzCore
import GpuFuzz
import HypervisorFuzz
import IpcFuzz
import ImageFuzz
import JournalFuzz
import InputFuzz
import MemoryFuzz
import NetFuzz
import NvmeFuzz
import ObjectFuzz
import PackagingFuzz
import RingPeerFuzz
import HardeningFuzz
import PanicFuzz
import PowerFuzz
import BootFuzz
import ProbeFuzz
import SyscallDispatchFuzz
import SyscallEntryFuzz
import SyncFuzz
import TvmmFuzz
import UpdateFuzz
import UsbFuzz
import VirtioFuzz

/// Every malformed-input target of the kernel, in a stable order.
public func fuzzDrivers() -> [FuzzDriver] {
  [
    FuzzDriver(ImageFuzz.self), FuzzDriver(ImagePagingFuzz.self),
    FuzzDriver(SyscallEntryFuzz.self), FuzzDriver(MemoryCallFuzz.self), FuzzDriver(NetFuzz.self), FuzzDriver(TcpStreamFuzz.self), FuzzDriver(NetFilterFuzz.self), FuzzDriver(NetFilterChainFuzz.self), FuzzDriver(EndpointCreateFuzz.self), FuzzDriver(FileSystemFuzz.self), FuzzDriver(HypervisorFuzz.self), FuzzDriver(VMXGuestFuzz.self), FuzzDriver(SVMExitFuzz.self), FuzzDriver(SystemExitFuzz.self), FuzzDriver(DirtyBitmapFuzz.self), FuzzDriver(RingPeerFuzz.self),
    FuzzDriver(HardeningFuzz.self), FuzzDriver(PanicFuzz.self), FuzzDriver(ProbeFuzz.self), FuzzDriver(ProbeVerifierFuzz.self), FuzzDriver(ProbeVerifiedAdmissionFuzz.self), FuzzDriver(BootFuzz.self),
    FuzzDriver(UpdateFuzz.self), FuzzDriver(AcpiFuzz.self), FuzzDriver(PciConfigFuzz.self),
    FuzzDriver(HidFuzz.self), FuzzDriver(InputRingFuzz.self), FuzzDriver(VirtioGuestFuzz.self),
    FuzzDriver(UsbDescriptorFuzz.self), FuzzDriver(UsbStorageFuzz.self), FuzzDriver(UsbNetBlocksFuzz.self),
    FuzzDriver(NvmeControllerFuzz.self), FuzzDriver(TvmmBlockFuzz.self), FuzzDriver(TvmmNatFuzz.self), FuzzDriver(TvmmMigrationFuzz.self),
    FuzzDriver(TvmmFsFuzz.self), FuzzDriver(TvmmVsockFuzz.self), FuzzDriver(TvmmIommuFuzz.self),
    FuzzDriver(TvmmTpmFuzz.self),
    FuzzDriver(GpuMemoryFuzz.self), FuzzDriver(GpuFenceFuzz.self), FuzzDriver(GpuDoorbellFuzz.self), FuzzDriver(GpuQueueFuzz.self),
    FuzzDriver(PowerWakeFuzz.self), FuzzDriver(ObjectHandleFuzz.self), FuzzDriver(PackagingFuzz.self), FuzzDriver(PackagingPlanningFuzz.self), FuzzDriver(PackagingArchiveFuzz.self), FuzzDriver(PackagingEvidenceFuzz.self), FuzzDriver(PackagingEvidenceSetFuzz.self), FuzzDriver(PackagingInventoryFuzz.self), FuzzDriver(ChannelWireFuzz.self), FuzzDriver(ServiceCallFuzz.self),
    FuzzDriver(SyncWaitFuzz.self), FuzzDriver(JournalFuzz.self), FuzzDriver(SyscallDispatchFuzz.self), FuzzDriver(BlockFuzz.self),
  ]
}
