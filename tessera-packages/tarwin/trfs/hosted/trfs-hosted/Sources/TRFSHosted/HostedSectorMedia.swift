import TarwinBlockHosted
import TarwinExFAT
import TarwinFAT
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS

/// The 4096-byte blocks of one hosted block image as the fixed-size sectors
/// a removable-volume byte medium expects. The device object remains the
/// owner of the image lock and file descriptor; this value is only its
/// sector-facing adapter. Read-only images naturally refuse writes in the
/// block layer, and the block layer's full-sync flush is the stable-storage
/// barrier of the sector contract.
public struct HostedBlockSectorMedia: SectorMedia {
  public let device: HostedBlockDevice

  public init(device: HostedBlockDevice) { self.device = device }

  public var sectorBytes: Int { HostedBlockDevice.blockBytes }
  public var sectorCount: UInt64 { device.blocks }

  public func readSector(_ sector: UInt64) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0, count: sectorBytes)
    let read = bytes.withUnsafeMutableBytes { device.read(sector, into: $0) }
    return read ? bytes : nil
  }

  public mutating func writeSector(_ sector: UInt64, bytes: ArraySlice<UInt8>) -> Bool {
    guard bytes.count == sectorBytes else { return false }
    return bytes.withUnsafeBytes { device.write(sector, from: $0) }
  }

  public mutating func flush() -> Bool { device.flush() }
}

/// Constructors joining a hosted block image, the sector-to-byte-range
/// adapter and the removable file-system server. Construction mounts the
/// volume before either ring endpoint is consumed by a server. A malformed
/// volume therefore cannot make a request appear answered or partially
/// applied; the caller keeps serving no volume at all.
public enum HostedRemovableServer {
  public static func fat(
    device: HostedBlockDevice, readOnly: Bool = false,
    clock: @escaping () -> FatStamp = { .epoch },
    epoch: UInt64, requests: consuming RingEndpoint, replies: consuming RingEndpoint
  ) -> FatFileServer<SectorVolumeMedia<HostedBlockSectorMedia>>? {
    guard let media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))
    else { return nil }
    let volume: FatFileSystem<SectorVolumeMedia<HostedBlockSectorMedia>>
    do {
      volume = try FatFileSystem(media, readOnly: readOnly || device.readOnly, clock: clock)
    } catch { return nil }
    return FatFileServer(
      handler: FatRequestHandler(volume), epoch: epoch,
      requests: requests, replies: replies)
  }

  public static func exFat(
    device: HostedBlockDevice, readOnly: Bool = false,
    clock: @escaping () -> ExFatStamp = { .epoch },
    epoch: UInt64, requests: consuming RingEndpoint, replies: consuming RingEndpoint
  ) -> ExFatFileServer<SectorVolumeMedia<HostedBlockSectorMedia>>? {
    guard let media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))
    else { return nil }
    let volume: ExFatFileSystem<SectorVolumeMedia<HostedBlockSectorMedia>>
    do {
      volume = try ExFatFileSystem(media, readOnly: readOnly || device.readOnly, clock: clock)
    } catch { return nil }
    return ExFatFileServer(
      handler: ExFatRequestHandler(volume), epoch: epoch,
      requests: requests, replies: replies)
  }
}
