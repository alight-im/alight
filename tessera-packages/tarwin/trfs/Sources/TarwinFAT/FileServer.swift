import TarwinFsWire
import TarwinReadOnlyFS

extension FatFileSystem: WritableVolume {}

/// Answers the A.5 requests of one mounted FAT volume; the request shapes
/// are `WritableRequestHandler`'s. The format has no links and no extended
/// attributes, so those operations are unsupported.
public typealias FatRequestHandler<M: MutableVolumeMedia> = WritableRequestHandler<FatFileSystem<M>>

/// The user-space server of one writable FAT volume.
public typealias FatFileServer<M: MutableVolumeMedia> = FsRequestServer<FatRequestHandler<M>>
