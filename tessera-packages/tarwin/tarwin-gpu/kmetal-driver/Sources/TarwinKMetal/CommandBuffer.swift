/// The kind of one recorded command.
public enum KMetalCommandKind: UInt8 {
  /// Fill a byte range with one byte value.
  case fill = 1
  /// Copy a byte range into another.
  case copy = 2
  /// Run a compute pipeline over an explicit thread space.
  case dispatch = 3
  /// Run a compute pipeline whose thread space the device reads from a
  /// validated indirect-arguments buffer when execution reaches the command.
  case indirectDispatch = 4
  /// Run a render pipeline over an explicit vertex and instance space.
  case draw = 5
  /// Run a render pipeline whose vertices the device reads through a
  /// validated index buffer.
  case indexedDraw = 6
  /// Run a render pipeline whose draw geometry the device reads from a
  /// validated indirect-arguments buffer when execution reaches the command.
  case indirectDraw = 7
  /// Run a render pipeline whose indices and draw geometry the device reads
  /// from validated index and indirect-arguments buffers at execution time.
  case indirectIndexedDraw = 8
  /// Copy a validated texel region between two textures.
  case textureCopy = 9
  /// Copy a validated texel region between linear buffer memory and a
  /// texture.
  case bufferTextureCopy = 10
  /// Generate every lower mip level of a texture from the level above it.
  case mipmapGeneration = 11
  /// Decode one frame through an explicit video session.
  case videoDecode = 12
  /// Encode one frame through an explicit video session.
  case videoEncode = 13
  /// Order execution and memory visibility between pipeline stages.
  case barrier = 14
  /// Invoke one verified accelerator program over explicit tensor memory.
  case acceleratorInvoke = 15
  /// Run a mesh render pipeline over an explicit object/mesh thread space.
  case meshDraw = 16
  /// Run a mesh render pipeline whose threadgroup counts the device reads
  /// from a validated indirect-arguments buffer when execution reaches the
  /// command.
  case indirectMeshDraw = 17
}

/// Why a command was not recorded or a buffer not committed.
public enum KMetalCommandRefusal: Equatable {
  /// The context's epoch ended.
  case contextLost
  /// The buffer or command belongs to another context.
  case wrongContext
  /// The context does not hold the operation class the command needs.
  case missingOperationClass
  /// The range is empty, leaves its buffer, or asks for access the buffer
  /// was not created with, or the buffer does not resolve.
  case invalidRange
  /// Copy source and destination overlap under one binding.
  case overlapping
  /// The pipeline does not resolve as a pipeline of the kind this command
  /// needs in this context.
  case invalidPipeline
  /// The dispatch thread space is not representable exactly.
  case invalidDispatch
  /// The draw geometry is not representable exactly.
  case invalidDraw
  /// The texture copy geometry, usage or object pair is not one the contract
  /// admits.
  case invalidTextureCopy
  /// The buffer/texture copy geometry, layout, usage or object pair is not
  /// one the contract admits.
  case invalidBufferTextureCopy
  /// The texture is not one mipmap generation can read and write in this
  /// context.
  case invalidMipmapGeneration
  /// The session, bitstream, output image or reference frames are not one
  /// explicit video operation of this context (Tarwin.md section 22.11).
  case invalidVideoOperation
  /// The barrier names no ordered work on one side or asks for a visibility
  /// outside the contract's bits.
  case invalidBarrier
  /// The accelerator invocation shape, memory set or object pairing is not
  /// one explicit accelerator invocation of this context.
  case invalidAcceleratorInvocation
  /// The command storage is full.
  case full
  /// The command buffer was committed; it records nothing more.
  case committed
}

/// A size on three dispatch axes. Grid sizes may have a zero axis, which is
/// an empty dispatch; a threadgroup size may not.
public struct KMetalDispatchSize: Equatable {
  public let width: UInt64
  public let height: UInt64
  public let depth: UInt64

  public init(_ width: UInt64, _ height: UInt64, _ depth: UInt64) {
    self.width = width
    self.height = height
    self.depth = depth
  }
}

/// Whether a dispatch's grid was expressed in threads or in whole
/// threadgroups. The distinction matters at a partial edge group.
public enum KMetalDispatchShape: UInt8 {
  case threads = 1
  case threadgroups = 2
}

/// The frozen pipeline facts a dispatch carries. They are copied out of the
/// admission when the command is encoded so execution never depends on a
/// client reference that may close while the batch is in flight.
public struct KMetalRecordedPipeline: Equatable {
  public let ticket: KMetalPipeline
  public let operation: UInt64
  public let engine: UInt64
  public let state: UInt64
  public let programCount: Int
  public let stage0: KMetalPipelineStage?
  public let stage1: KMetalPipelineStage?
  public let stage2: KMetalPipelineStage?
  public let stage3: KMetalPipelineStage?

  internal init(ticket: KMetalPipeline, description: KMetalPipelineDescription) {
    self.ticket = ticket
    operation = description.operation
    engine = description.engine
    state = description.state
    programCount = description.programCount
    stage0 = description.stages.0
    stage1 = description.stages.1
    stage2 = description.stages.2
    stage3 = description.stages.3
  }

  internal func matches(_ description: KMetalPipelineDescription) -> Bool {
    operation == description.operation && engine == description.engine
      && state == description.state && programCount == description.programCount
      && stage0 == description.stages.0 && stage1 == description.stages.1
      && stage2 == description.stages.2 && stage3 == description.stages.3
  }
}

/// One direct compute dispatch. `threadgroupsPerGrid` is exact whether the
/// client named threads or threadgroups; `threadsPerGrid` is the exact thread
/// bound of a non-uniform dispatch, or the whole multiplied grid of a uniform
/// one. Resource binding and hardware-limit validation are the family
/// backend's command validation: this record carries the pipeline, geometry
/// and lifetime evidence every implementation needs.
public struct KMetalRecordedDispatch: Equatable {
  public let shape: KMetalDispatchShape
  public let threadgroupsPerGrid: KMetalDispatchSize
  public let threadsPerGrid: KMetalDispatchSize
  public let threadsPerThreadgroup: KMetalDispatchSize
  public let pipeline: KMetalRecordedPipeline
}

/// Which indirect compute layout the device reads when execution reaches the
/// command. The words are unsigned 32-bit little-endian values in the layout
/// KMetal's indirect dispatch arguments use.
public enum KMetalIndirectDispatchForm: UInt8, Equatable {
  /// Three threadgroup counts; the threadgroup size was fixed when the
  /// command was encoded.
  case threadgroups = 1
  /// Three thread counts of the grid followed by three thread counts of one
  /// threadgroup.
  case threads = 2

  /// Bytes of indirect arguments the form reads.
  public var argumentBytes: UInt64 {
    switch self {
    case .threadgroups: return 12
    case .threads: return 24
    }
  }
}

/// The primitive topology of one draw. The values are the driver contract's
/// own; a family backend maps them to its hardware's topology encoding.
public enum KMetalPrimitiveKind: UInt8, Equatable {
  case point = 1
  case line = 2
  case lineStrip = 3
  case triangle = 4
  case triangleStrip = 5
}

/// The width of one index in an indexed draw's index buffer.
public enum KMetalIndexKind: UInt8, Equatable {
  case uint16 = 1
  case uint32 = 2

  /// Bytes of one index.
  public var bytes: UInt64 {
    switch self {
    case .uint16: return 2
    case .uint32: return 4
    }
  }
}

/// One direct draw. The geometry is exact as the client expressed it: a zero
/// vertex or instance count is an empty draw, recorded as such rather than
/// refused or dropped. Vertex buffer bindings, render targets and hardware
/// limits are the family backend's command validation: this record carries
/// the pipeline, geometry and lifetime evidence every implementation needs.
public struct KMetalRecordedDraw: Equatable {
  public let primitive: KMetalPrimitiveKind
  public let vertexStart: UInt64
  public let vertexCount: UInt64
  public let instanceCount: UInt64
  public let baseInstance: UInt64
  public let pipeline: KMetalRecordedPipeline
}

/// One indexed draw. `indices` is the validated device-read range the device
/// reads the draw's indices from: exactly `indexCount` indices of `index`
/// width from the buffer offset the client named, empty when `indexCount` is
/// zero because the device reads nothing for an empty draw. `baseVertex` is
/// signed exactly as the client expressed it. Vertex buffer bindings, render
/// targets and hardware limits are the family backend's command validation.
public struct KMetalRecordedIndexedDraw: Equatable {
  public let primitive: KMetalPrimitiveKind
  public let indexCount: UInt64
  public let index: KMetalIndexKind
  public let indices: KMetalBufferRange
  public let baseVertex: Int64
  public let instanceCount: UInt64
  public let baseInstance: UInt64
  public let pipeline: KMetalRecordedPipeline
}

/// One indirect compute dispatch. `arguments` is the validated device-read
/// range the device reads when execution reaches the command; its contents
/// deliberately are not copied or treated as command evidence at encode time.
/// `threadsPerThreadgroup` is the fixed group size of the threadgroups form
/// and nil when the memory itself carries it. Resource binding and
/// hardware-limit validation are the family backend's command validation;
/// this record carries the exact memory, pipeline, context and lifetime
/// evidence every implementation needs.
public struct KMetalRecordedIndirectDispatch: Equatable {
  public let form: KMetalIndirectDispatchForm
  public let arguments: KMetalBufferRange
  public let threadsPerThreadgroup: KMetalDispatchSize?
  public let pipeline: KMetalRecordedPipeline
}

/// One indirect draw. `arguments` is the validated 16-byte device-read range
/// the device reads the draw's vertex count, instance count, vertex start and
/// base instance from when execution reaches the command; those bytes are
/// deliberately not copied or trusted at encode time. Vertex buffer bindings,
/// render targets, family state and hardware limits remain the family
/// backend's command validation.
public struct KMetalRecordedIndirectDraw: Equatable {
  public let primitive: KMetalPrimitiveKind
  public let arguments: KMetalBufferRange
  public let pipeline: KMetalRecordedPipeline
}

/// One indirect indexed draw. `arguments` is the validated 20-byte
/// device-read range the device reads the draw's index count, instance count,
/// first index, signed base vertex and base instance from when execution
/// reaches the command. `indices` is the validated device-read extent the
/// client declared for the index buffer; which prefix of it the device reads
/// is execution-time data. Neither memory range's contents are copied or
/// trusted at encode time.
public struct KMetalRecordedIndirectIndexedDraw: Equatable {
  public let primitive: KMetalPrimitiveKind
  public let index: KMetalIndexKind
  public let indices: KMetalBufferRange
  public let arguments: KMetalBufferRange
  public let pipeline: KMetalRecordedPipeline
}

/// One direct mesh draw. `grid` is exact as the client expressed it: whole
/// threadgroups for `.threadgroups`, or threads for `.threads`. When the
/// grid is in threads, execution divides it by the object threadgroup size
/// of a pipeline with object work and by the mesh threadgroup size of one
/// without it; the generic admission deliberately does not interpret the
/// family pipeline's stage roles, so the record preserves both exact group
/// sizes rather than guessing that division. A zero grid axis is an empty
/// mesh draw. Object payload layout, mesh output limits, render targets,
/// resource bindings and hardware limits remain the family backend's
/// validation: this record carries the pipeline, geometry and lifetime
/// evidence every implementation needs.
public struct KMetalRecordedMeshDraw: Equatable {
  public let shape: KMetalDispatchShape
  public let grid: KMetalDispatchSize
  public let threadsPerObjectThreadgroup: KMetalDispatchSize
  public let threadsPerMeshThreadgroup: KMetalDispatchSize
  public let pipeline: KMetalRecordedPipeline
}

/// One indirect mesh draw. `arguments` is the validated 12-byte device-read
/// range the device reads three unsigned 32-bit threadgroup counts from when
/// execution reaches the command; those bytes are deliberately not copied or
/// trusted at encode time. The object and mesh threadgroup sizes are fixed
/// exact command facts. Object payload layout, mesh output limits, resource
/// bindings, device-dependent indirect mesh support and hardware limits
/// remain the family backend's validation.
public struct KMetalRecordedIndirectMeshDraw: Equatable {
  public let arguments: KMetalBufferRange
  public let threadsPerObjectThreadgroup: KMetalDispatchSize
  public let threadsPerMeshThreadgroup: KMetalDispatchSize
  public let pipeline: KMetalRecordedPipeline
}

/// A texel position inside one mip level and slice of a texture. Coordinates
/// are exact unsigned texel coordinates; negative client input never reaches
/// this driver contract.
public struct KMetalTextureOrigin: Equatable {
  public let x: UInt64
  public let y: UInt64
  public let z: UInt64

  public init(x: UInt64 = 0, y: UInt64 = 0, z: UInt64 = 0) {
    self.x = x
    self.y = y
    self.z = z
  }
}

/// A texel extent on three axes.
public struct KMetalTextureExtent: Equatable {
  public let width: UInt64
  public let height: UInt64
  public let depth: UInt64

  public init(width: UInt64, height: UInt64, depth: UInt64 = 1) {
    self.width = width
    self.height = height
    self.depth = depth
  }
}

/// The frozen texture facts a copy command carries. They are copied out of
/// admission when the command is encoded so execution never depends on a
/// client reference that may close while the batch is in flight.
public struct KMetalRecordedTexture: Equatable {
  public let ticket: KMetalTexture
  public let binding: UInt64
  public let width: UInt32
  public let height: UInt32
  public let depth: UInt32
  public let layers: UInt32
  public let mipLevels: UInt32
  public let sampleCount: UInt32
  public let format: UInt32
  public let layout: UInt32
  public let compression: UInt32
  public let usage: UInt64

  internal init(ticket: KMetalTexture, description: KMetalTextureDescription) {
    self.ticket = ticket
    binding = description.binding
    width = description.width
    height = description.height
    depth = description.depth
    layers = description.layers
    mipLevels = description.mipLevels
    sampleCount = description.sampleCount
    format = description.format
    layout = description.layout
    compression = description.compression
    usage = description.usage
  }

  internal func matches(_ description: KMetalTextureDescription) -> Bool {
    binding == description.binding && width == description.width && height == description.height
      && depth == description.depth && layers == description.layers
      && mipLevels == description.mipLevels && sampleCount == description.sampleCount
      && format == description.format && layout == description.layout
      && compression == description.compression && usage == description.usage
  }
}

/// One texture-to-texture copy. The origins and size are exact texel geometry
/// validated against the two textures' mip levels; slice, compressed-block and
/// family layout constraints beyond that geometry remain the family backend's
/// command validation.
public struct KMetalRecordedTextureCopy: Equatable {
  public let source: KMetalRecordedTexture
  public let destination: KMetalRecordedTexture
  public let sourceSlice: UInt32
  public let sourceLevel: UInt32
  public let sourceOrigin: KMetalTextureOrigin
  public let destinationSlice: UInt32
  public let destinationLevel: UInt32
  public let destinationOrigin: KMetalTextureOrigin
  public let size: KMetalTextureExtent
}

/// Which side of a buffer/texture copy is read and which is written.
public enum KMetalBufferTextureCopyDirection: UInt8, Equatable {
  /// Linear buffer memory is the source and the texture the destination.
  case bufferToTexture = 1
  /// The texture is the source and linear buffer memory the destination.
  case textureToBuffer = 2
}

/// One copy between linear buffer memory and a texture. `rowBytes` is the
/// exact payload bytes of one row of `size.width` in the texture's format,
/// resolved by the family or KMetal's format knowledge before the driver
/// contract is entered; `bytesPerRow` and `bytesPerImage` are the exact
/// strides of the linear layout. The recorded buffer range is the exact
/// transfer extent derived from those three values, never a client's
/// unbounded claim. Compressed-block alignment, texel-format density and
/// family layout constraints remain the family backend's validation.
public struct KMetalRecordedBufferTextureCopy: Equatable {
  public let direction: KMetalBufferTextureCopyDirection
  public let texture: KMetalRecordedTexture
  public let buffer: KMetalBufferRange
  public let slice: UInt32
  public let level: UInt32
  public let origin: KMetalTextureOrigin
  public let size: KMetalTextureExtent
  public let rowBytes: UInt64
  public let bytesPerRow: UInt64
  public let bytesPerImage: UInt64
}

/// One mipmap generation over every slice of one texture. The operation
/// reads each level and writes the next lower level in ascending level order;
/// filtering precision, format support and whether the work runs on the
/// device or the host remain the family backend's execution choice. A texture
/// with one level is an exact no-op record, as the command is in KMetal.
public struct KMetalRecordedMipmapGeneration: Equatable {
  public let texture: KMetalRecordedTexture
}

/// The frozen video session facts a decode or encode command carries. They
/// are copied out of admission when the command is encoded so execution never
/// depends on a client reference that may close while the batch is in flight.
public struct KMetalRecordedVideoSession: Equatable {
  public let ticket: KMetalVideoSession
  public let kind: KMetalVideoSessionKind
  public let codec: UInt32
  public let profile: UInt32
  public let level: UInt32
  public let minWidth: UInt32
  public let maxWidth: UInt32
  public let minHeight: UInt32
  public let maxHeight: UInt32
  public let referenceCapacity: UInt32
  public let outputFormat: UInt32
  public let protected: Bool

  internal init(ticket: KMetalVideoSession, description: KMetalVideoSessionDescription) {
    self.ticket = ticket
    kind = description.kind
    codec = description.codec
    profile = description.profile
    level = description.level
    minWidth = description.minWidth
    maxWidth = description.maxWidth
    minHeight = description.minHeight
    maxHeight = description.maxHeight
    referenceCapacity = description.referenceCapacity
    outputFormat = description.outputFormat
    protected = description.protected
  }

  internal func matches(_ description: KMetalVideoSessionDescription) -> Bool {
    kind == description.kind && codec == description.codec && profile == description.profile
      && level == description.level && minWidth == description.minWidth
      && maxWidth == description.maxWidth && minHeight == description.minHeight
      && maxHeight == description.maxHeight
      && referenceCapacity == description.referenceCapacity
      && outputFormat == description.outputFormat && protected == description.protected
  }
}

/// One explicit video object frozen into a command. The admission ticket is
/// retained for exact use counting while `description` is the private copy of
/// the facts validated when the command was encoded. Commit must resolve the
/// ticket to exactly these facts again; a numerical object ID alone is never
/// enough evidence.
public struct KMetalRecordedVideoObject: Equatable {
  public let ticket: KMetalVideoObject
  public let description: KMetalVideoObjectDescription

  internal init(ticket: KMetalVideoObject, description: KMetalVideoObjectDescription) {
    self.ticket = ticket
    self.description = description
  }

  internal func matches(_ description: KMetalVideoObjectDescription) -> Bool {
    self.description == description
  }

  public var binding: UInt64 { description.binding }
  public var role: KMetalVideoObjectRole { description.role }
  public var format: UInt32 { description.format }
  public var usage: UInt64 { description.usage }
}

/// The bitstream object and exact byte extent one video operation uses.
/// Decode names a bitstream-input object and reads the range; encode names a
/// bitstream-output object and writes it.
public struct KMetalRecordedVideoBitstream: Equatable {
  public let object: KMetalRecordedVideoObject
  public let range: KMetalBufferRange

  internal init(object: KMetalRecordedVideoObject, range: KMetalBufferRange) {
    self.object = object
    self.range = range
  }
}

/// One explicit video decode or encode operation (Tarwin.md section 22.11
/// rule 1). The session, bitstream, output image, reference frames and any
/// reconstruction or entropy state are explicit object admissions with exact
/// lifetimes. Bitstream parsing, codec reference-list construction and the
/// meaning of reconstruction or entropy state remain the family backend's
/// validation; the driver never scans ambient memory for headers or frames,
/// so nothing beyond these objects is read or written.
///
/// The record holds at most `referenceLimit` reference frames, the most one
/// frame's reference picture lists of the codecs this contract serves can
/// name; a command whose frame references more is not representable and is
/// refused rather than truncated.
public struct KMetalRecordedVideoOperation {
  /// The most reference frames one command can name.
  public static let referenceLimit = 16

  public let session: KMetalRecordedVideoSession
  public let bitstream: KMetalRecordedVideoBitstream
  /// The output image: the reconstructed frame of a decode, the source
  /// frame of an encode.
  public let output: KMetalRecordedVideoObject
  /// The reference frames the operation reads, in the order the client
  /// named them; entries past `referenceCount` are nil.
  public let references: InlineArray<16, KMetalRecordedVideoObject?>
  public let referenceCount: Int
  /// Optional explicit reconstruction state the family validated for this
  /// command. Its presence or absence is never inferred from memory bytes.
  public let reconstruction: KMetalRecordedVideoObject?
  /// Optional explicit entropy state the family validated for this command.
  public let entropyState: KMetalRecordedVideoObject?

  internal init(
    session: KMetalRecordedVideoSession, bitstream: KMetalRecordedVideoBitstream,
    output: KMetalRecordedVideoObject,
    references: InlineArray<16, KMetalRecordedVideoObject?>, referenceCount: Int,
    reconstruction: KMetalRecordedVideoObject?, entropyState: KMetalRecordedVideoObject?
  ) {
    self.session = session
    self.bitstream = bitstream
    self.output = output
    self.references = references
    self.referenceCount = referenceCount
    self.reconstruction = reconstruction
    self.entropyState = entropyState
  }

  /// The reference frame at `index`, or nil when the index is not below
  /// `referenceCount`.
  public func reference(_ index: Int) -> KMetalRecordedVideoObject? {
    guard index >= 0, index < referenceCount else { return nil }
    return references[index]
  }
}

extension KMetalRecordedVideoOperation: Equatable {
  public static func == (a: Self, b: Self) -> Bool {
    guard a.session == b.session, a.bitstream == b.bitstream, a.output == b.output,
      a.referenceCount == b.referenceCount, a.reconstruction == b.reconstruction,
      a.entropyState == b.entropyState
    else { return false }
    for index in 0..<referenceLimit where a.references[index] != b.references[index] {
      return false
    }
    return true
  }
}


/// One exact byte extent of a buffer an accelerator invocation may use.
/// The family decides the tensor or parameter meaning of the bytes; this
/// generic contract validates only ownership, direction and lifetime.
public struct KMetalAcceleratorMemorySlice: Equatable {
  public let buffer: KMetalBuffer
  public let offset: UInt64
  public let bytes: UInt64

  public init(buffer: KMetalBuffer, offset: UInt64 = 0, bytes: UInt64) {
    self.buffer = buffer
    self.offset = offset
    self.bytes = bytes
  }
}

/// The fixed direct tensor-list capacity of one accelerator invocation.
/// Larger models name a family-private descriptor array in device memory;
/// the direct list is for the objects whose individual ownership the command
/// must prove. Eight is the contract's fixed storage bound, not a scan of
/// client memory.
public enum KMetalAcceleratorInvocationLimits {
  public static let maximumTensorRanges = 8
}

/// Validated buffer ranges of one input or output tensor list. Entries past
/// `count` are nil and never inspected.
public struct KMetalAcceleratorRangeList {
  public let ranges: InlineArray<8, KMetalBufferRange?>
  public let count: Int

  internal init(
    ranges: InlineArray<8, KMetalBufferRange?>, count: Int
  ) {
    self.ranges = ranges
    self.count = count
  }

  /// The range at `index`, or nil when outside the admitted list.
  public func range(_ index: Int) -> KMetalBufferRange? {
    guard index >= 0, index < count else { return nil }
    return ranges[index]
  }
}

extension KMetalAcceleratorRangeList: Equatable {
  public static func == (a: Self, b: Self) -> Bool {
    guard a.count == b.count else { return false }
    for index in 0..<KMetalAcceleratorInvocationLimits.maximumTensorRanges
    where a.ranges[index] != b.ranges[index] {
      return false
    }
    return true
  }
}

/// The private, validated copy of one accelerator invocation. The pipeline is
/// the same verified compute-program admission a dispatch uses, but the work
/// is not a thread-grid dispatch: tensor accelerators consume a family-private
/// invocation descriptor plus explicit input/output/scratch memory. Those
/// descriptor bytes are never copied or interpreted here; the record carries
/// their exact validated device range, so mutable client memory cannot become
/// authority after encoding.
public struct KMetalRecordedAcceleratorInvocation {
  public let pipeline: KMetalRecordedPipeline
  /// Family-private invocation parameters, device-read at execution time.
  public let parameters: KMetalBufferRange
  /// Tensor inputs, each device-read.
  public let inputs: KMetalAcceleratorRangeList
  /// Tensor outputs, each device-written and pairwise disjoint.
  public let outputs: KMetalAcceleratorRangeList
  /// Optional scratch memory with device read/write access. It overlaps no
  /// parameter, input or output range of the same binding.
  public let scratch: KMetalBufferRange?

  internal init(
    pipeline: KMetalRecordedPipeline, parameters: KMetalBufferRange,
    inputs: KMetalAcceleratorRangeList, outputs: KMetalAcceleratorRangeList,
    scratch: KMetalBufferRange?
  ) {
    self.pipeline = pipeline
    self.parameters = parameters
    self.inputs = inputs
    self.outputs = outputs
    self.scratch = scratch
  }
}

extension KMetalRecordedAcceleratorInvocation: Equatable {
  public static func == (a: Self, b: Self) -> Bool {
    a.pipeline == b.pipeline && a.parameters == b.parameters
      && a.inputs == b.inputs && a.outputs == b.outputs && a.scratch == b.scratch
  }
}

/// Pipeline stages a barrier orders. The values are the bit positions of
/// KMetal's stage mask; bits not listed here are carried exactly for the
/// family backend to accept or reject, since `all` is a wildcard rather than
/// a finite enumeration of future hardware stages.
public enum KMetalStage {
  public static let vertex: UInt64 = 1 << 0
  public static let fragment: UInt64 = 1 << 1
  public static let tile: UInt64 = 1 << 2
  public static let object: UInt64 = 1 << 3
  public static let mesh: UInt64 = 1 << 4
  public static let resourceState: UInt64 = 1 << 26
  public static let dispatch: UInt64 = 1 << 27
  public static let blit: UInt64 = 1 << 28
  public static let accelerationStructure: UInt64 = 1 << 29
  public static let machineLearning: UInt64 = 1 << 30
  /// Every stage the API can name, including future bits in its wildcard.
  /// This is KMetal's exact `Int.max` stage wildcard on its 64-bit interface,
  /// fixed here so the driver-neutral stream does not depend on the host's
  /// integer width.
  public static let all: UInt64 = 0x7fff_ffff_ffff_ffff
}

/// How far a barrier makes writes visible.
public enum KMetalVisibility {
  public static let none: UInt64 = 0
  public static let device: UInt64 = 1
  public static let resourceAlias: UInt64 = 2
  /// Every visibility bit the contract defines.
  public static let mask: UInt64 = 3
}

/// The frozen ordering facts of one barrier. The masks are exact: execution
/// reaches later `beforeStages` work only after earlier `afterStages` work,
/// with writes visible as `visibility` states. A barrier touches no memory
/// object itself; the work it orders carries the object validation and
/// entitlement authority. The family backend owns the hardware meaning of
/// each stage bit.
public struct KMetalRecordedBarrier: Equatable {
  public let afterStages: UInt64
  public let beforeStages: UInt64
  public let visibility: UInt64

  internal init(afterStages: UInt64, beforeStages: UInt64, visibility: UInt64) {
    self.afterStages = afterStages
    self.beforeStages = beforeStages
    self.visibility = visibility
  }
}

/// One recorded command, validated and copied into private storage when it
/// was encoded (Tarwin.md section 22.5 rule 3: validation happens on private
/// copies). What it carries is the driver's evidence — the local object
/// binding, the GPU address and the exact byte count — never client memory
/// or a client-computed address. A dispatch instead carries its frozen
/// pipeline and thread space in `dispatch`.
public struct KMetalRecordedCommand: Equatable {
  public let kind: KMetalCommandKind
  /// The validated destination range.
  public let destination: KMetalBufferRange
  /// The validated source range of a copy; nil for a fill.
  public let source: KMetalBufferRange?
  /// The fill byte.
  public let value: UInt8
  /// The frozen direct compute dispatch; nil for a fill, copy or indirect
  /// dispatch.
  public let dispatch: KMetalRecordedDispatch?
  /// The frozen indirect compute dispatch; nil for every other command.
  public let indirectDispatch: KMetalRecordedIndirectDispatch?
  /// The frozen direct draw; nil for every other command.
  public let draw: KMetalRecordedDraw?
  /// The frozen indexed draw; nil for every other command.
  public let indexedDraw: KMetalRecordedIndexedDraw?
  /// The frozen indirect draw; nil for every other command.
  public let indirectDraw: KMetalRecordedIndirectDraw?
  /// The frozen indirect indexed draw; nil for every other command.
  public let indirectIndexedDraw: KMetalRecordedIndirectIndexedDraw?
  /// The frozen direct mesh draw; nil for every other command.
  public let meshDraw: KMetalRecordedMeshDraw?
  /// The frozen indirect mesh draw; nil for every other command.
  public let indirectMeshDraw: KMetalRecordedIndirectMeshDraw?
  /// The frozen texture copy; nil for every other command.
  public let textureCopy: KMetalRecordedTextureCopy?
  /// The frozen buffer/texture copy; nil for every other command.
  public let bufferTextureCopy: KMetalRecordedBufferTextureCopy?
  /// The frozen mipmap generation; nil for every other command.
  public let mipmapGeneration: KMetalRecordedMipmapGeneration?
  /// The frozen video operation; nil for every other command.
  public let videoOperation: KMetalRecordedVideoOperation?
  /// The frozen barrier; nil for every other command.
  public let barrier: KMetalRecordedBarrier?
  /// The frozen accelerator invocation; nil for every other command.
  public let acceleratorInvocation: KMetalRecordedAcceleratorInvocation?
}

/// Caller-owned storage of one command.
public struct KMetalCommandSlot {
  internal var live = false
  internal var kind: KMetalCommandKind = .fill
  internal var destination = KMetalBufferRange(
    buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0)
  internal var source: KMetalBufferRange?
  internal var value: UInt8 = 0
  internal var dispatch: KMetalRecordedDispatch?
  internal var indirectDispatch: KMetalRecordedIndirectDispatch?
  internal var draw: KMetalRecordedDraw?
  internal var indexedDraw: KMetalRecordedIndexedDraw?
  internal var indirectDraw: KMetalRecordedIndirectDraw?
  internal var indirectIndexedDraw: KMetalRecordedIndirectIndexedDraw?
  internal var meshDraw: KMetalRecordedMeshDraw?
  internal var indirectMeshDraw: KMetalRecordedIndirectMeshDraw?
  internal var textureCopy: KMetalRecordedTextureCopy?
  internal var bufferTextureCopy: KMetalRecordedBufferTextureCopy?
  internal var mipmapGeneration: KMetalRecordedMipmapGeneration?
  internal var videoOperation: KMetalRecordedVideoOperation?
  internal var barrier: KMetalRecordedBarrier?
  internal var acceleratorInvocation: KMetalRecordedAcceleratorInvocation?

  public init() {}
}

/// A command buffer of one context (Tarwin.md sections 22.5, 22.6 and 22.8).
///
/// Encoding validates API-visible state before anything is recorded: the
/// context is live, each command's operation class is one the context holds,
/// every range resolves in the buffer table of the context's own address
/// space with the device access the command needs, a copy's source and
/// destination are disjoint under one binding, and a dispatch names a compute
/// pipeline of the same live context. What is recorded is the validated
/// private copy; nothing executes because bytes were written (section 22.8
/// rule 1).
///
/// A ``KMetalExecutionEngine`` submission counts an execution lease on the
/// committed buffer. Every finish overload refuses while that lease exists,
/// so object memory cannot drain behind a device merely because a family
/// called finish early; the lease ends only after exact terminal ownership.
///
/// Submission is explicit: `commit` revalidates every named buffer and
/// pipeline against the live context and epoch, counts one use of each object
/// a command names, and freezes the buffer. The family executor publishes the
/// frozen commands to its device only through execution ownership such as
/// ``KMetalExecutionEngine`` and calls `finish` only after that ownership is
/// terminally drained and its exact buffer lease is released. Finishing ends
/// each use commit counted, so a buffer or pipeline closed meanwhile releases
/// its memory only when the device no longer names it (section 22.6 rule 1).
/// A command buffer that is never committed holds no use and its destruction
/// releases nothing.
///
/// The storage is caller-owned and fixed; encoding a command past its
/// capacity is a refusal, never a reallocation.
public struct KMetalCommandBuffer: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<KMetalCommandSlot>
  /// The context this buffer records for: one process, one adapter, one
  /// device epoch.
  public let process: UInt64
  public let context: UInt64
  public let epoch: UInt64
  private var count = 0
  /// The buffer was committed; the uses are counted and it records no more.
  public private(set) var committed = false
  /// The executor reported the batch completed or discarded.
  public private(set) var finished = false
  /// Execution-engine references admitted but not yet terminally released.
  /// A family cannot end object uses while one of these references exists.
  internal var executionUses = 0

  /// Identity of the caller-owned record storage, stable for one buffer even
  /// when the noncopyable buffer value itself moves.
  internal var storageIdentity: UInt64 {
    UInt64(UInt(bitPattern: slots.baseAddress!))
  }

  internal mutating func beginExecutionUse() -> Bool {
    guard executionUses == 0 else { return false }
    executionUses = 1
    return true
  }

  internal mutating func endExecutionUse() {
    if executionUses != 0 { executionUses -= 1 }
  }

  /// Start a command buffer in a live context. nil when the context takes no
  /// work or the storage is empty or already used. Each encoding operation
  /// checks the operation class its own command needs, so a compute-only
  /// context can record compute without carrying render authority.
  public init?(
    context: borrowing KMetalContext,
    slots: UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) {
    guard context.acceptsWork, !slots.isEmpty else { return nil }
    for index in slots.indices where slots[index].live { return nil }
    self.slots = slots
    process = context.process
    self.context = context.id
    epoch = context.epoch
  }

  /// The number of commands recorded.
  public var commandCount: Int { count }

  /// The recorded private copy of the command at `index`, or nil. An
  /// executor reads only this: GPU addresses, bindings and pipeline facts
  /// validated when the command was encoded and again when the buffer was
  /// committed.
  public func command(_ index: Int) -> KMetalRecordedCommand? {
    guard index >= 0, index < count, slots[index].live else { return nil }
    let slot = slots[index]
    return KMetalRecordedCommand(
      kind: slot.kind, destination: slot.destination, source: slot.source, value: slot.value,
      dispatch: slot.dispatch, indirectDispatch: slot.indirectDispatch,
      draw: slot.draw, indexedDraw: slot.indexedDraw,
      indirectDraw: slot.indirectDraw, indirectIndexedDraw: slot.indirectIndexedDraw,
      meshDraw: slot.meshDraw, indirectMeshDraw: slot.indirectMeshDraw,
      textureCopy: slot.textureCopy, bufferTextureCopy: slot.bufferTextureCopy,
      mipmapGeneration: slot.mipmapGeneration, videoOperation: slot.videoOperation,
      barrier: slot.barrier, acceleratorInvocation: slot.acceleratorInvocation)
  }

  /// Whether `context` is the one this buffer records for, still live.
  private func admits(_ context: borrowing KMetalContext) -> KMetalCommandRefusal? {
    guard context.process == process, context.id == self.context, context.epoch == epoch
    else { return .wrongContext }
    guard context.acceptsWork else { return .contextLost }
    return nil
  }

  private mutating func record(
    kind: KMetalCommandKind, destination: KMetalBufferRange, source: KMetalBufferRange?,
    value: UInt8, dispatch: KMetalRecordedDispatch? = nil,
    indirectDispatch: KMetalRecordedIndirectDispatch? = nil,
    draw: KMetalRecordedDraw? = nil, indexedDraw: KMetalRecordedIndexedDraw? = nil,
    indirectDraw: KMetalRecordedIndirectDraw? = nil,
    indirectIndexedDraw: KMetalRecordedIndirectIndexedDraw? = nil,
    meshDraw: KMetalRecordedMeshDraw? = nil,
    indirectMeshDraw: KMetalRecordedIndirectMeshDraw? = nil,
    textureCopy: KMetalRecordedTextureCopy? = nil,
    bufferTextureCopy: KMetalRecordedBufferTextureCopy? = nil,
    mipmapGeneration: KMetalRecordedMipmapGeneration? = nil,
    videoOperation: KMetalRecordedVideoOperation? = nil,
    barrier: KMetalRecordedBarrier? = nil,
    acceleratorInvocation: KMetalRecordedAcceleratorInvocation? = nil
  ) -> KMetalCommandRefusal? {
    guard count < slots.count else { return .full }
    slots[count].live = true
    slots[count].kind = kind
    slots[count].destination = destination
    slots[count].source = source
    slots[count].value = value
    slots[count].dispatch = dispatch
    slots[count].indirectDispatch = indirectDispatch
    slots[count].draw = draw
    slots[count].indexedDraw = indexedDraw
    slots[count].indirectDraw = indirectDraw
    slots[count].indirectIndexedDraw = indirectIndexedDraw
    slots[count].meshDraw = meshDraw
    slots[count].indirectMeshDraw = indirectMeshDraw
    slots[count].textureCopy = textureCopy
    slots[count].bufferTextureCopy = bufferTextureCopy
    slots[count].mipmapGeneration = mipmapGeneration
    slots[count].videoOperation = videoOperation
    slots[count].barrier = barrier
    slots[count].acceleratorInvocation = acceleratorInvocation
    count += 1
    return nil
  }

  /// Record execution and memory ordering between `afterStages` and
  /// `beforeStages` (Tarwin.md sections 22.5 rule 3 and 22.8). Both masks
  /// must be nonzero and stay inside the API's exact `all` wildcard; unknown
  /// stage bits inside that wildcard are carried exactly for the family
  /// backend because it intentionally covers future stages, while visibility
  /// outside the defined bits is refused. A barrier
  /// names no memory object of its own, but it is still work of the command
  /// stream and therefore requires either the render or compute class: the
  /// work it orders carries the object validation and engine authority. The
  /// family executor interprets the masks in command order; recording or
  /// committing the barrier itself moves no work.
  public mutating func barrier(
    afterStages: UInt64, beforeStages: UInt64, visibility: UInt64,
    context: borrowing KMetalContext
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.operations & (KMetalOperation.render | KMetalOperation.compute) != 0
    else { return .missingOperationClass }
    guard afterStages != 0, beforeStages != 0,
      afterStages & ~KMetalStage.all == 0, beforeStages & ~KMetalStage.all == 0,
      visibility & ~KMetalVisibility.mask == 0
    else { return .invalidBarrier }
    let ordering = KMetalRecordedBarrier(
      afterStages: afterStages, beforeStages: beforeStages, visibility: visibility)
    return record(
      kind: .barrier, destination: Self.emptyRange(), source: nil, value: 0,
      barrier: ordering)
  }

  /// Record a fill of `bytes` at `offset` of `buffer` with `value`. The
  /// destination must carry device-write access (Tarwin.md section 22.7
  /// rule 3). Returns the refusal, or nil when the command was recorded.
  public mutating func fill(
    _ buffer: KMetalBuffer, offset: UInt64, bytes: UInt64, value: UInt8,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(KMetalOperation.render) else { return .missingOperationClass }
    guard
      let range = buffers.range(
        of: buffer, offset: offset, bytes: bytes, access: KMetalBufferAccess.deviceWrite,
        context: context)
    else { return .invalidRange }
    return record(kind: .fill, destination: range, source: nil, value: value)
  }

  /// Record a copy of `bytes` from `sourceOffset` of `source` to
  /// `destinationOffset` of `destination`. The source must carry
  /// device-read access and the destination device-write access; under one
  /// binding the two ranges must be disjoint (Tarwin.md section 22.5 rule
  /// 3). Returns the refusal, or nil when the command was recorded.
  public mutating func copy(
    from source: KMetalBuffer, sourceOffset: UInt64,
    to destination: KMetalBuffer, destinationOffset: UInt64, bytes: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(KMetalOperation.render) else { return .missingOperationClass }
    guard
      let sourceRange = buffers.range(
        of: source, offset: sourceOffset, bytes: bytes,
        access: KMetalBufferAccess.deviceRead, context: context),
      let destinationRange = buffers.range(
        of: destination, offset: destinationOffset, bytes: bytes,
        access: KMetalBufferAccess.deviceWrite, context: context)
    else { return .invalidRange }
    if sourceRange.binding == destinationRange.binding {
      let sourceEnd = sourceRange.address + sourceRange.bytes
      let destinationEnd = destinationRange.address + destinationRange.bytes
      guard sourceRange.address >= destinationEnd || destinationRange.address >= sourceEnd
      else { return .overlapping }
    }
    return record(kind: .copy, destination: destinationRange, source: sourceRange, value: 0)
  }

  private static func positive(_ size: KMetalDispatchSize) -> Bool {
    size.width != 0 && size.height != 0 && size.depth != 0
  }

  private static func roundedThreadgroupAxis(_ threads: UInt64, perThreadgroup: UInt64) -> UInt64? {
    guard perThreadgroup != 0 else { return nil }
    let rounded = threads.addingReportingOverflow(perThreadgroup - 1)
    guard !rounded.overflow else { return nil }
    return rounded.partialValue / perThreadgroup
  }

  private static func threadgroups(
    for threadsPerGrid: KMetalDispatchSize, perThreadgroup: KMetalDispatchSize
  ) -> KMetalDispatchSize? {
    guard positive(perThreadgroup),
      let width = roundedThreadgroupAxis(threadsPerGrid.width, perThreadgroup: perThreadgroup.width),
      let height = roundedThreadgroupAxis(threadsPerGrid.height, perThreadgroup: perThreadgroup.height),
      let depth = roundedThreadgroupAxis(threadsPerGrid.depth, perThreadgroup: perThreadgroup.depth)
    else { return nil }
    return KMetalDispatchSize(width, height, depth)
  }

  private static func multipliedAxis(_ threadgroups: UInt64, perThreadgroup: UInt64) -> UInt64? {
    let product = threadgroups.multipliedReportingOverflow(by: perThreadgroup)
    return product.overflow ? nil : product.partialValue
  }

  private static func wholeGrid(
    for threadgroupsPerGrid: KMetalDispatchSize, perThreadgroup: KMetalDispatchSize
  ) -> KMetalDispatchSize? {
    guard positive(perThreadgroup),
      let width = multipliedAxis(threadgroupsPerGrid.width, perThreadgroup: perThreadgroup.width),
      let height = multipliedAxis(threadgroupsPerGrid.height, perThreadgroup: perThreadgroup.height),
      let depth = multipliedAxis(threadgroupsPerGrid.depth, perThreadgroup: perThreadgroup.depth)
    else { return nil }
    return KMetalDispatchSize(width, height, depth)
  }

  private mutating func recordDispatch(
    pipeline: KMetalPipeline, shape: KMetalDispatchShape,
    threadgroupsPerGrid: KMetalDispatchSize, threadsPerGrid: KMetalDispatchSize,
    threadsPerThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(KMetalOperation.compute) else { return .missingOperationClass }
    guard
      let description = pipelines.resolve(pipeline, context: context),
      description.kind == .compute, description.operation == KMetalOperation.compute
    else { return .invalidPipeline }
    let dispatch = KMetalRecordedDispatch(
      shape: shape, threadgroupsPerGrid: threadgroupsPerGrid, threadsPerGrid: threadsPerGrid,
      threadsPerThreadgroup: threadsPerThreadgroup,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .dispatch,
      destination: KMetalBufferRange(
        buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0),
      source: nil, value: 0, dispatch: dispatch)
  }

  /// Record a non-uniform compute dispatch. `threadsPerGrid` is the exact
  /// thread bound; a zero axis is an empty dispatch. The threadgroup count is
  /// each axis divided by its positive threadgroup size and rounded up, and
  /// an unrepresentable count refuses the command. Hardware limits and the
  /// resources the pipeline reads or writes remain the family backend's
  /// validation; this command proves the pipeline, context, epoch, geometry
  /// and lifetime the backend publishes against.
  public mutating func dispatchThreads(
    pipeline: KMetalPipeline, threadsPerGrid: KMetalDispatchSize,
    threadsPerThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    guard
      let threadgroupsPerGrid = Self.threadgroups(
        for: threadsPerGrid, perThreadgroup: threadsPerThreadgroup)
    else { return .invalidDispatch }
    return recordDispatch(
      pipeline: pipeline, shape: .threads, threadgroupsPerGrid: threadgroupsPerGrid,
      threadsPerGrid: threadsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup,
      context: context, pipelines: pipelines)
  }

  /// Record a uniform compute dispatch in whole threadgroups. A zero axis is
  /// an empty dispatch; the multiplied exact thread grid must be
  /// representable. The same pipeline, context, family-resource and hardware
  /// validation rules as `dispatchThreads` apply.
  public mutating func dispatchThreadgroups(
    pipeline: KMetalPipeline, threadgroupsPerGrid: KMetalDispatchSize,
    threadsPerThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    guard
      let threadsPerGrid = Self.wholeGrid(
        for: threadgroupsPerGrid, perThreadgroup: threadsPerThreadgroup)
    else { return .invalidDispatch }
    return recordDispatch(
      pipeline: pipeline, shape: .threadgroups, threadgroupsPerGrid: threadgroupsPerGrid,
      threadsPerGrid: threadsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup,
      context: context, pipelines: pipelines)
  }

  private static func emptyRange() -> KMetalBufferRange {
    KMetalBufferRange(buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0)
  }

  private func admitsComputeDispatch(
    _ context: borrowing KMetalContext
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(KMetalOperation.compute) else { return .missingOperationClass }
    return nil
  }

  private func computePipelineDescription(
    _ pipeline: KMetalPipeline, context: borrowing KMetalContext,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalPipelineDescription? {
    guard
      let description = pipelines.resolve(pipeline, context: context),
      description.kind == .compute, description.operation == KMetalOperation.compute
    else { return nil }
    return description
  }

  private mutating func recordIndirectDispatch(
    pipeline: KMetalPipeline, description: KMetalPipelineDescription,
    form: KMetalIndirectDispatchForm,
    threadsPerThreadgroup: KMetalDispatchSize?, arguments: KMetalBufferRange
  ) -> KMetalCommandRefusal? {
    guard arguments.address & 3 == 0 else { return .invalidDispatch }
    let indirect = KMetalRecordedIndirectDispatch(
      form: form, arguments: arguments, threadsPerThreadgroup: threadsPerThreadgroup,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .indirectDispatch, destination: Self.emptyRange(), source: nil, value: 0,
      indirectDispatch: indirect)
  }

  /// Record an indirect dispatch in whole threadgroups. When execution
  /// reaches the command the device reads three unsigned 32-bit threadgroup
  /// counts from `indirectOffset` of `indirectBuffer`; those bytes are not
  /// copied or trusted at encode time. What is validated now is exactly what
  /// can be validated before publication: the live context and compute
  /// pipeline, the positive fixed threadgroup size, and a naturally aligned
  /// twelve-byte device-read range of one buffer of the same context.
  /// Hardware limits and the resources the pipeline uses remain the family
  /// backend's command validation.
  public mutating func dispatchThreadgroups(
    pipeline: KMetalPipeline, indirectBuffer: KMetalBuffer, indirectOffset: UInt64,
    threadsPerThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    guard Self.positive(threadsPerThreadgroup) else { return .invalidDispatch }
    if let refusal = admitsComputeDispatch(context) { return refusal }
    guard let description = computePipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard
      let range = buffers.range(
        of: indirectBuffer, offset: indirectOffset,
        bytes: KMetalIndirectDispatchForm.threadgroups.argumentBytes,
        access: KMetalBufferAccess.deviceRead, context: context)
    else { return .invalidRange }
    return recordIndirectDispatch(
      pipeline: pipeline, description: description, form: .threadgroups,
      threadsPerThreadgroup: threadsPerThreadgroup, arguments: range)
  }

  /// Record an indirect dispatch in whole threadgroups, naming the indirect
  /// arguments by GPU address as KMetal's encoder does. The whole twelve-byte
  /// range must resolve inside one device-read buffer of the asking context's
  /// address space, and its first GPU address must be 4-byte aligned.
  public mutating func dispatchThreadgroups(
    pipeline: KMetalPipeline, indirectAddress: UInt64,
    threadsPerThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    space: borrowing KMetalAddressAllocator, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    guard Self.positive(threadsPerThreadgroup) else { return .invalidDispatch }
    if let refusal = admitsComputeDispatch(context) { return refusal }
    guard let description = computePipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard
      let range = buffers.range(
        at: indirectAddress, bytes: KMetalIndirectDispatchForm.threadgroups.argumentBytes,
        access: KMetalBufferAccess.deviceRead, context: context, space: space)
    else { return .invalidRange }
    return recordIndirectDispatch(
      pipeline: pipeline, description: description, form: .threadgroups,
      threadsPerThreadgroup: threadsPerThreadgroup, arguments: range)
  }

  /// Record an indirect non-uniform dispatch. When execution reaches the
  /// command the device reads six unsigned 32-bit values from `indirectOffset`
  /// of `indirectBuffer`: three thread counts of the grid followed by three
  /// thread counts of one threadgroup. The same memory, pipeline, context and
  /// family validation rules as the threadgroup form apply; because the
  /// threadgroup size itself is execution-time data, only the exact 24-byte
  /// device-read range and its alignment are validated here.
  public mutating func dispatchThreads(
    pipeline: KMetalPipeline, indirectBuffer: KMetalBuffer, indirectOffset: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsComputeDispatch(context) { return refusal }
    guard let description = computePipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard
      let range = buffers.range(
        of: indirectBuffer, offset: indirectOffset,
        bytes: KMetalIndirectDispatchForm.threads.argumentBytes,
        access: KMetalBufferAccess.deviceRead, context: context)
    else { return .invalidRange }
    return recordIndirectDispatch(
      pipeline: pipeline, description: description, form: .threads,
      threadsPerThreadgroup: nil, arguments: range)
  }

  /// Record an indirect non-uniform dispatch, naming the indirect arguments
  /// by GPU address. The whole 24-byte range must resolve inside one
  /// device-read buffer of the asking context's address space, and its first
  /// GPU address must be 4-byte aligned.
  public mutating func dispatchThreads(
    pipeline: KMetalPipeline, indirectAddress: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    space: borrowing KMetalAddressAllocator, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsComputeDispatch(context) { return refusal }
    guard let description = computePipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard
      let range = buffers.range(
        at: indirectAddress, bytes: KMetalIndirectDispatchForm.threads.argumentBytes,
        access: KMetalBufferAccess.deviceRead, context: context, space: space)
    else { return .invalidRange }
    return recordIndirectDispatch(
      pipeline: pipeline, description: description, form: .threads,
      threadsPerThreadgroup: nil, arguments: range)
  }


  private static func acceleratorRange(
    _ slice: KMetalAcceleratorMemorySlice, access: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable
  ) -> KMetalBufferRange? {
    buffers.range(
      of: slice.buffer, offset: slice.offset, bytes: slice.bytes,
      access: access, context: context)
  }

  private static func acceleratorRanges(
    _ slices: UnsafeBufferPointer<KMetalAcceleratorMemorySlice>, access: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable
  ) -> KMetalAcceleratorRangeList? {
    guard slices.count <= KMetalAcceleratorInvocationLimits.maximumTensorRanges else { return nil }
    var ranges = InlineArray<8, KMetalBufferRange?>(repeating: nil)
    for index in slices.indices {
      guard let range = acceleratorRange(slices[index], access: access, context: context, buffers: buffers)
      else { return nil }
      ranges[index] = range
    }
    return KMetalAcceleratorRangeList(ranges: ranges, count: slices.count)
  }

  private static func spansOverlap(_ first: KMetalBufferRange, _ second: KMetalBufferRange) -> Bool {
    guard first.binding == second.binding, first.bytes != 0, second.bytes != 0 else { return false }
    return first.offset < second.offset + second.bytes
      && second.offset < first.offset + first.bytes
  }

  private static func acceleratorRangeOverlaps(
    _ range: KMetalBufferRange, list: KMetalAcceleratorRangeList
  ) -> Bool {
    for index in 0..<list.count {
      if let other = list.ranges[index], spansOverlap(range, other) { return true }
    }
    return false
  }

  /// Record one explicit accelerator invocation through a compute pipeline
  /// (Tarwin.md sections 22.5, 22.6, 22.7, 22.8 and 22.11 rule 2). Unlike a
  /// GPU thread-grid dispatch, an accelerator program consumes a family-private
  /// invocation descriptor and tensor memory. Encoding validates the live
  /// context and compute class, resolves the compute pipeline again, validates
  /// every direct input as device-read memory, every direct output as
  /// device-write memory, the invocation descriptor as device-read memory and
  /// optional scratch as device-read/write memory of the same context. It
  /// rejects writable ranges that overlap under one binding: outputs are
  /// pairwise disjoint, outputs overlap no input or descriptor, and scratch
  /// overlaps none of them. Inputs may alias one another or the descriptor
  /// because read-sharing has no write-after-read hazard.
  ///
  /// The descriptor bytes, tensor shapes, data types, operator semantics and
  /// hardware limits remain family validation of the private command copy at
  /// execution submission; they are execution-time data and are never copied
  /// or trusted here. What this command proves is the part portable correctness
  /// depends on: verified-program ownership, exact context/epoch, explicit
  /// memory direction, disjoint writable ownership and object lifetime. A
  /// family-private descriptor array can name further tensors indirectly, but
  /// the family must prove those objects through the same admission and drain
  /// rules before publication.
  public mutating func invokeAccelerator(
    pipeline: KMetalPipeline,
    parameters: KMetalAcceleratorMemorySlice,
    inputs: UnsafeBufferPointer<KMetalAcceleratorMemorySlice>,
    outputs: UnsafeBufferPointer<KMetalAcceleratorMemorySlice>,
    scratch: KMetalAcceleratorMemorySlice? = nil,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsComputeDispatch(context) { return refusal }
    guard !inputs.isEmpty || !outputs.isEmpty,
      inputs.count <= KMetalAcceleratorInvocationLimits.maximumTensorRanges,
      outputs.count <= KMetalAcceleratorInvocationLimits.maximumTensorRanges
    else { return .invalidAcceleratorInvocation }
    guard let description = computePipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard
      let parameterRange = Self.acceleratorRange(
        parameters, access: KMetalBufferAccess.deviceRead, context: context, buffers: buffers),
      let inputRanges = Self.acceleratorRanges(
        inputs, access: KMetalBufferAccess.deviceRead, context: context, buffers: buffers),
      let outputRanges = Self.acceleratorRanges(
        outputs, access: KMetalBufferAccess.deviceWrite, context: context, buffers: buffers)
    else { return .invalidRange }
    for outputIndex in 0..<outputRanges.count {
      guard let output = outputRanges.ranges[outputIndex] else { return .invalidAcceleratorInvocation }
      if Self.spansOverlap(output, parameterRange)
        || Self.acceleratorRangeOverlaps(output, list: inputRanges)
      { return .overlapping }
      for otherIndex in 0..<outputIndex {
        if let other = outputRanges.ranges[otherIndex], Self.spansOverlap(output, other) {
          return .overlapping
        }
      }
    }
    var scratchRange: KMetalBufferRange? = nil
    if let scratch {
      guard let range = Self.acceleratorRange(
        scratch, access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite,
        context: context, buffers: buffers)
      else { return .invalidRange }
      if Self.spansOverlap(range, parameterRange)
        || Self.acceleratorRangeOverlaps(range, list: inputRanges)
        || Self.acceleratorRangeOverlaps(range, list: outputRanges)
      { return .overlapping }
      scratchRange = range
    }
    let invocation = KMetalRecordedAcceleratorInvocation(
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description),
      parameters: parameterRange, inputs: inputRanges, outputs: outputRanges,
      scratch: scratchRange)
    return record(
      kind: .acceleratorInvoke, destination: Self.emptyRange(), source: nil, value: 0,
      acceleratorInvocation: invocation)
  }

  private static func mipDimension(_ base: UInt32, level: UInt32) -> UInt64 {
    let shifts = min(level, 32)
    let shifted = shifts == 32 ? 0 : base >> shifts
    return UInt64(max(1, shifted))
  }

  private static func textureRegionFits(
    _ origin: KMetalTextureOrigin, size: KMetalTextureExtent,
    description: KMetalTextureDescription, level: UInt32
  ) -> Bool {
    let width = mipDimension(description.width, level: level)
    let height = mipDimension(description.height, level: level)
    let depth = mipDimension(description.depth, level: level)
    return origin.x <= width && size.width <= width - origin.x
      && origin.y <= height && size.height <= height - origin.y
      && origin.z <= depth && size.depth <= depth - origin.z
  }

  private static func texelSpansOverlap(
    _ firstStart: UInt64, _ firstCount: UInt64, _ secondStart: UInt64, _ secondCount: UInt64
  ) -> Bool {
    firstStart < secondStart + secondCount && secondStart < firstStart + firstCount
  }

  private static func textureRegionsOverlap(
    sourceOrigin: KMetalTextureOrigin, destinationOrigin: KMetalTextureOrigin,
    size: KMetalTextureExtent
  ) -> Bool {
    texelSpansOverlap(sourceOrigin.x, size.width, destinationOrigin.x, size.width)
      && texelSpansOverlap(sourceOrigin.y, size.height, destinationOrigin.y, size.height)
      && texelSpansOverlap(sourceOrigin.z, size.depth, destinationOrigin.z, size.depth)
  }

  /// Record a copy of a texel region between two textures of the same live
  /// context (Tarwin.md sections 22.5, 22.6, 22.7 and 22.8). Encoding
  /// validates the context and render operation class, resolves both textures
  /// again rather than trusting client object numbers, requires explicit
  /// blit-source and blit-destination usage, checks exact format, compression
  /// and sample-count compatibility, the destination and source slices and
  /// mip levels, and the whole region against both mip extents. A region of
  /// zero extent is no submission at all. Two regions of one binding in one
  /// slice and level must be disjoint; compressed-block alignment, layout
  /// constraints and hardware limits are the family backend's validation,
  /// since those facts are family-private. The recorded command freezes both
  /// texture admissions, and the texture-aware commit counts both objects so
  /// memory cannot leave while the device may still read or write them.
  public mutating func copy(
    from sourceTexture: KMetalTexture, sourceSlice: UInt32, sourceLevel: UInt32,
    sourceOrigin: KMetalTextureOrigin, size: KMetalTextureExtent,
    to destinationTexture: KMetalTexture, destinationSlice: UInt32,
    destinationLevel: UInt32, destinationOrigin: KMetalTextureOrigin,
    context: borrowing KMetalContext, textures: borrowing KMetalTextureTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard size.width != 0, size.height != 0, size.depth != 0 else { return .invalidTextureCopy }
    guard
      let sourceDescription = textures.resolve(sourceTexture, context: context),
      let destinationDescription = textures.resolve(destinationTexture, context: context)
    else { return .invalidTextureCopy }
    guard
      sourceDescription.permitsUsage(KMetalTextureUsage.blitSource),
      destinationDescription.permitsUsage(KMetalTextureUsage.blitDestination),
      sourceDescription.format == destinationDescription.format,
      sourceDescription.compression == destinationDescription.compression,
      sourceDescription.sampleCount == destinationDescription.sampleCount,
      sourceSlice < sourceDescription.layers, sourceLevel < sourceDescription.mipLevels,
      destinationSlice < destinationDescription.layers,
      destinationLevel < destinationDescription.mipLevels,
      Self.textureRegionFits(
        sourceOrigin, size: size, description: sourceDescription, level: sourceLevel),
      Self.textureRegionFits(
        destinationOrigin, size: size, description: destinationDescription,
        level: destinationLevel)
    else { return .invalidTextureCopy }
    if sourceDescription.usage & KMetalTextureUsage.protected != 0,
      destinationDescription.usage & KMetalTextureUsage.protected == 0
    { return .invalidTextureCopy }
    if sourceDescription.binding == destinationDescription.binding,
      sourceSlice == destinationSlice, sourceLevel == destinationLevel,
      Self.textureRegionsOverlap(
        sourceOrigin: sourceOrigin, destinationOrigin: destinationOrigin, size: size)
    { return .overlapping }
    let copy = KMetalRecordedTextureCopy(
      source: KMetalRecordedTexture(ticket: sourceTexture, description: sourceDescription),
      destination: KMetalRecordedTexture(ticket: destinationTexture, description: destinationDescription),
      sourceSlice: sourceSlice, sourceLevel: sourceLevel, sourceOrigin: sourceOrigin,
      destinationSlice: destinationSlice, destinationLevel: destinationLevel,
      destinationOrigin: destinationOrigin, size: size)
    return record(
      kind: .textureCopy, destination: Self.emptyRange(), source: nil, value: 0,
      textureCopy: copy)
  }

  /// Derive the exact linear extent of a texture-region transfer. The
  /// strides are part of the command's layout, not hints: rows may not
  /// overlap (`rowBytes <= bytesPerRow`) and one depth slice's whole extent
  /// may not overlap the next (`layerBytes <= bytesPerImage`). Overflow is
  /// a refusal because an extent that cannot be represented cannot be
  /// validated.
  private static func linearTextureTransferBytes(
    size: KMetalTextureExtent, rowBytes: UInt64, bytesPerRow: UInt64,
    bytesPerImage: UInt64
  ) -> UInt64? {
    guard size.width != 0, size.height != 0, size.depth != 0,
      rowBytes != 0, bytesPerRow != 0, bytesPerImage != 0,
      rowBytes <= bytesPerRow
    else { return nil }
    let rowSpans = (size.height - 1).multipliedReportingOverflow(by: bytesPerRow)
    guard !rowSpans.overflow else { return nil }
    let layer = rowSpans.partialValue.addingReportingOverflow(rowBytes)
    guard !layer.overflow, layer.partialValue <= bytesPerImage else { return nil }
    let imageSpans = (size.depth - 1).multipliedReportingOverflow(by: bytesPerImage)
    guard !imageSpans.overflow else { return nil }
    let total = imageSpans.partialValue.addingReportingOverflow(layer.partialValue)
    guard !total.overflow else { return nil }
    return total.partialValue
  }

  private mutating func recordBufferTextureCopy(
    direction: KMetalBufferTextureCopyDirection,
    buffer: KMetalBuffer, bufferOffset: UInt64,
    texture: KMetalTexture, slice: UInt32, level: UInt32,
    origin: KMetalTextureOrigin, size: KMetalTextureExtent,
    rowBytes: UInt64, bytesPerRow: UInt64, bytesPerImage: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    textures: borrowing KMetalTextureTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = textures.resolve(texture, context: context) else {
      return .invalidBufferTextureCopy
    }
    let textureUsage = direction == .bufferToTexture
      ? KMetalTextureUsage.blitDestination : KMetalTextureUsage.blitSource
    guard description.permitsUsage(textureUsage),
      slice < description.layers, level < description.mipLevels,
      Self.textureRegionFits(origin, size: size, description: description, level: level)
    else { return .invalidBufferTextureCopy }
    // There is no unprotected linear-buffer form of protected memory in
    // this contract. A protected texture may therefore never be read back
    // into a buffer here; capture and readback are subject to Tarwin.md
    // section 22.10 rule 5 as much as presentation is.
    if direction == .textureToBuffer,
      description.usage & KMetalTextureUsage.protected != 0
    { return .invalidBufferTextureCopy }
    guard
      let bytes = Self.linearTextureTransferBytes(
        size: size, rowBytes: rowBytes, bytesPerRow: bytesPerRow,
        bytesPerImage: bytesPerImage)
    else { return .invalidBufferTextureCopy }
    let access = direction == .bufferToTexture
      ? KMetalBufferAccess.deviceRead : KMetalBufferAccess.deviceWrite
    guard
      let range = buffers.range(
        of: buffer, offset: bufferOffset, bytes: bytes, access: access, context: context)
    else { return .invalidRange }
    if range.binding == description.binding { return .overlapping }
    let copy = KMetalRecordedBufferTextureCopy(
      direction: direction,
      texture: KMetalRecordedTexture(ticket: texture, description: description),
      buffer: range, slice: slice, level: level, origin: origin, size: size,
      rowBytes: rowBytes, bytesPerRow: bytesPerRow, bytesPerImage: bytesPerImage)
    return record(
      kind: .bufferTextureCopy, destination: Self.emptyRange(), source: nil, value: 0,
      bufferTextureCopy: copy)
  }

  /// Record a copy from linear buffer memory into a texture region. The
  /// buffer range validated is exactly the extent derived from `size`,
  /// `rowBytes` and the two strides, and must carry device-read access.
  /// `rowBytes` is the exact payload bytes of one row of the region in the
  /// texture's format; compressed-block and format-density validation remain
  /// the family backend's because the generic table preserves format tokens
  /// without interpreting them.
  public mutating func copyFromBuffer(
    _ source: KMetalBuffer, sourceOffset: UInt64,
    rowBytes: UInt64, bytesPerRow: UInt64, bytesPerImage: UInt64,
    toTexture destination: KMetalTexture, destinationSlice: UInt32,
    destinationLevel: UInt32, destinationOrigin: KMetalTextureOrigin,
    size: KMetalTextureExtent,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    textures: borrowing KMetalTextureTable
  ) -> KMetalCommandRefusal? {
    recordBufferTextureCopy(
      direction: .bufferToTexture, buffer: source, bufferOffset: sourceOffset,
      texture: destination, slice: destinationSlice, level: destinationLevel,
      origin: destinationOrigin, size: size,
      rowBytes: rowBytes, bytesPerRow: bytesPerRow, bytesPerImage: bytesPerImage,
      context: context, buffers: buffers, textures: textures)
  }

  /// Record a copy from a texture region into linear buffer memory. The
  /// destination range validated is exactly the extent derived from `size`,
  /// `rowBytes` and the two strides, and must carry device-write access.
  /// Protected texture memory is refused outright: this contract has no
  /// protected linear-buffer evidence, and readback through ordinary memory
  /// would expose plaintext.
  public mutating func copyFromTexture(
    _ source: KMetalTexture, sourceSlice: UInt32, sourceLevel: UInt32,
    sourceOrigin: KMetalTextureOrigin, size: KMetalTextureExtent,
    toBuffer destination: KMetalBuffer, destinationOffset: UInt64,
    rowBytes: UInt64, bytesPerRow: UInt64, bytesPerImage: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    textures: borrowing KMetalTextureTable
  ) -> KMetalCommandRefusal? {
    recordBufferTextureCopy(
      direction: .textureToBuffer, buffer: destination, bufferOffset: destinationOffset,
      texture: source, slice: sourceSlice, level: sourceLevel,
      origin: sourceOrigin, size: size,
      rowBytes: rowBytes, bytesPerRow: bytesPerRow, bytesPerImage: bytesPerImage,
      context: context, buffers: buffers, textures: textures)
  }

  /// Record generation of every lower mip level of `texture`, in every
  /// slice, from the level immediately above it. Encoding validates the live
  /// context, render operation class and texture admission, and requires
  /// both blit-source and blit-destination usage because the operation reads
  /// each level and writes the next one. A one-level texture is recorded as
  /// the no-op KMetal defines. Multisample textures admit no mip chain here:
  /// sample resolution is family state, not a generic scaled copy. Texture
  /// format, compression, filtering precision and the device/host execution
  /// choice remain the family backend's validation and execution concern;
  /// this record freezes the exact texture evidence and texture-aware commit
  /// holds the object until the device no longer names it.
  public mutating func generateMipmaps(
    for texture: KMetalTexture,
    context: borrowing KMetalContext, textures: borrowing KMetalTextureTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = textures.resolve(texture, context: context),
      description.permitsUsage(KMetalTextureUsage.blitSource),
      description.permitsUsage(KMetalTextureUsage.blitDestination),
      description.sampleCount == 1 || description.mipLevels == 1
    else { return .invalidMipmapGeneration }
    let generation = KMetalRecordedMipmapGeneration(
      texture: KMetalRecordedTexture(ticket: texture, description: description))
    return record(
      kind: .mipmapGeneration, destination: Self.emptyRange(), source: nil, value: 0,
      mipmapGeneration: generation)
  }

  private func admitsVideoWork(
    _ context: borrowing KMetalContext, operation: UInt64
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(operation) else { return .missingOperationClass }
    return nil
  }

  /// Resolve one explicit object admission for one exact role of `session`.
  /// The object table has already composed storage kind, memory direction,
  /// dimensions, format, protectedness and reference capacity at admission;
  /// encoding revalidates the live generation and then freezes the private
  /// description. A ticket of another session, role, context or epoch is not
  /// evidence even when its numeric identifier is plausible.
  private static func validateVideoObject(
    _ object: KMetalVideoObject, role: KMetalVideoObjectRole,
    session: KMetalVideoSession, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    objects: borrowing KMetalVideoObjectTable
  ) -> KMetalVideoObjectDescription? {
    guard let description = objects.resolve(object, context: context, sessions: sessions),
      description.session == session, description.role == role
    else { return nil }
    return description
  }

  /// Record one explicit video operation: the shared validation of
  /// `decodeVideo` and `encodeVideo` (Tarwin.md sections 22.5, 22.6 and
  /// 22.11). Encoding resolves the session and every object admission again
  /// against the live context and epoch rather than trusting client object
  /// numbers. The bitstream is a bitstream-input object with device-read
  /// memory for decode or a bitstream-output object with device-write memory
  /// for encode; the image endpoint is an output-image object for decode or
  /// an input-image object for encode; references, reconstruction buffers
  /// and entropy state carry their exact roles. The byte extent must lie
  /// inside the admitted bitstream object without overflow, and bitstream
  /// memory may not share a binding with image or codec-state memory the
  /// operation also accesses. Bitstream contents, headers, reference-list
  /// construction and the codec meaning of reconstruction and entropy state
  /// remain execution-time data and the family backend's validation.
  private mutating func recordVideoOperation(
    kind: KMetalVideoSessionKind, session: KMetalVideoSession,
    bitstream: KMetalVideoObject, bitstreamOffset: UInt64, bitstreamBytes: UInt64,
    image: KMetalVideoObject, references: UnsafeBufferPointer<KMetalVideoObject>,
    entropyState: KMetalVideoObject?, reconstruction: KMetalVideoObject?,
    context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    objects: borrowing KMetalVideoObjectTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsVideoWork(context, operation: kind.operation) { return refusal }
    guard let sessionDescription = sessions.resolve(session, context: context),
      sessionDescription.kind == kind
    else { return .invalidVideoOperation }
    guard references.count <= KMetalRecordedVideoOperation.referenceLimit,
      references.count <= sessionDescription.referenceCapacity
    else { return .invalidVideoOperation }

    let bitstreamRole = kind == .decode ? KMetalVideoObjectRole.bitstreamInput : .bitstreamOutput
    let imageRole = kind == .decode ? KMetalVideoObjectRole.outputImage : .inputImage
    guard
      let bitstreamDescription = Self.validateVideoObject(
        bitstream, role: bitstreamRole, session: session, context: context,
        sessions: sessions, objects: objects),
      let imageDescription = Self.validateVideoObject(
        image, role: imageRole, session: session, context: context,
        sessions: sessions, objects: objects)
    else { return .invalidVideoOperation }
    guard bitstreamBytes != 0, bitstreamOffset < bitstreamDescription.bytes,
      bitstreamBytes <= bitstreamDescription.bytes - bitstreamOffset
    else { return .invalidRange }
    let address = bitstreamDescription.address.addingReportingOverflow(bitstreamOffset)
    guard !address.overflow else { return .invalidRange }

    // Every object binding of the frame is distinct. A write-through role
    // can therefore never alias bitstream, reference, entropy,
    // reconstruction or image memory, and even two read roles cannot hide an
    // aliased object behind two admissions.
    var bindings = InlineArray<20, UInt64>(repeating: 0)
    var bindingCount = 0
    func admitBinding(_ binding: UInt64) -> Bool {
      for index in 0..<bindingCount where bindings[index] == binding { return false }
      bindings[bindingCount] = binding
      bindingCount += 1
      return true
    }
    guard admitBinding(bitstreamDescription.binding), admitBinding(imageDescription.binding)
    else { return .overlapping }

    var frames = InlineArray<16, KMetalRecordedVideoObject?>(repeating: nil)
    for index in references.indices {
      let reference = references[index]
      guard reference != image,
        let description = Self.validateVideoObject(
          reference, role: .referenceFrame, session: session, context: context,
          sessions: sessions, objects: objects)
      else { return .invalidVideoOperation }
      guard admitBinding(description.binding) else { return .overlapping }
      frames[index] = KMetalRecordedVideoObject(ticket: reference, description: description)
    }

    var entropyRecord: KMetalRecordedVideoObject? = nil
    if let entropyState {
      guard
        let description = Self.validateVideoObject(
          entropyState, role: .entropyState, session: session, context: context,
          sessions: sessions, objects: objects)
      else { return .invalidVideoOperation }
      guard admitBinding(description.binding) else { return .overlapping }
      entropyRecord = KMetalRecordedVideoObject(ticket: entropyState, description: description)
    }
    var reconstructionRecord: KMetalRecordedVideoObject? = nil
    if let reconstruction {
      guard
        let description = Self.validateVideoObject(
          reconstruction, role: .reconstructionBuffer, session: session, context: context,
          sessions: sessions, objects: objects)
      else { return .invalidVideoOperation }
      guard admitBinding(description.binding) else { return .overlapping }
      reconstructionRecord = KMetalRecordedVideoObject(
        ticket: reconstruction, description: description)
    }

    let bitstreamObject = KMetalRecordedVideoObject(
      ticket: bitstream, description: bitstreamDescription)
    let range = KMetalBufferRange(
      buffer: bitstreamDescription.buffer, binding: bitstreamDescription.binding,
      offset: bitstreamOffset, address: address.partialValue, bytes: bitstreamBytes)
    let operation = KMetalRecordedVideoOperation(
      session: KMetalRecordedVideoSession(ticket: session, description: sessionDescription),
      bitstream: KMetalRecordedVideoBitstream(object: bitstreamObject, range: range),
      output: KMetalRecordedVideoObject(ticket: image, description: imageDescription),
      references: frames, referenceCount: references.count,
      reconstruction: reconstructionRecord, entropyState: entropyRecord)
    return record(
      kind: kind == .decode ? .videoDecode : .videoEncode,
      destination: Self.emptyRange(), source: nil, value: 0, videoOperation: operation)
  }

  /// Record the decode of one frame through `session` (Tarwin.md sections
  /// 22.5, 22.6 and 22.11 rule 1). The compressed bitstream is the exact
  /// device-read range `bitstreamBytes` at `bitstreamOffset` of the explicit
  /// bitstream-input object; the reconstructed frame is written to the
  /// explicit output-image object. `references` names every explicit
  /// reference-frame object the decode reads. `entropyState` and
  /// `reconstruction` are optional only because codec families differ in
  /// whether they expose that state to a frame operation; when present they
  /// must be explicit objects of their exact roles. Commit revalidates and
  /// counts the session and every object admission exactly once.
  public mutating func decodeVideo(
    session: KMetalVideoSession,
    bitstream: KMetalVideoObject, bitstreamOffset: UInt64, bitstreamBytes: UInt64,
    output: KMetalVideoObject, references: UnsafeBufferPointer<KMetalVideoObject>,
    entropyState: KMetalVideoObject?, reconstruction: KMetalVideoObject?,
    context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    objects: borrowing KMetalVideoObjectTable
  ) -> KMetalCommandRefusal? {
    recordVideoOperation(
      kind: .decode, session: session,
      bitstream: bitstream, bitstreamOffset: bitstreamOffset, bitstreamBytes: bitstreamBytes,
      image: output, references: references,
      entropyState: entropyState, reconstruction: reconstruction,
      context: context, sessions: sessions, objects: objects)
  }

  /// Record the encode of one frame through `session`. The source frame is
  /// the explicit input-image object `input`; the compressed bitstream is
  /// written to the exact device-write range of the explicit
  /// bitstream-output object. Reference, entropy and reconstruction objects
  /// follow the same explicit admission rules as decode. Commit revalidates
  /// and counts every admission exactly once.
  public mutating func encodeVideo(
    session: KMetalVideoSession,
    bitstream: KMetalVideoObject, bitstreamOffset: UInt64, bitstreamBytes: UInt64,
    input: KMetalVideoObject, references: UnsafeBufferPointer<KMetalVideoObject>,
    entropyState: KMetalVideoObject?, reconstruction: KMetalVideoObject?,
    context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    objects: borrowing KMetalVideoObjectTable
  ) -> KMetalCommandRefusal? {
    recordVideoOperation(
      kind: .encode, session: session,
      bitstream: bitstream, bitstreamOffset: bitstreamOffset, bitstreamBytes: bitstreamBytes,
      image: input, references: references,
      entropyState: entropyState, reconstruction: reconstruction,
      context: context, sessions: sessions, objects: objects)
  }

  private func recordsPipelineWork() -> Bool {
    for index in 0..<count where slots[index].live && Self.isPipelineWork(slots[index].kind) {
      return true
    }
    return false
  }

  private func recordsTextureWork() -> Bool {
    for index in 0..<count
    where slots[index].live
      && (slots[index].kind == .textureCopy || slots[index].kind == .bufferTextureCopy
        || slots[index].kind == .mipmapGeneration)
    {
      return true
    }
    return false
  }

  private func recordsVideoWork() -> Bool {
    for index in 0..<count
    where slots[index].live
      && (slots[index].kind == .videoDecode || slots[index].kind == .videoEncode)
    {
      return true
    }
    return false
  }

  private static func isVideoWork(_ kind: KMetalCommandKind) -> Bool {
    kind == .videoDecode || kind == .videoEncode
  }

  private static func isPipelineWork(_ kind: KMetalCommandKind) -> Bool {
    switch kind {
    case .dispatch, .indirectDispatch, .draw, .indexedDraw, .indirectDraw, .indirectIndexedDraw,
      .meshDraw, .indirectMeshDraw, .acceleratorInvoke:
      return true
    case .fill, .copy, .textureCopy, .bufferTextureCopy, .mipmapGeneration,
      .videoDecode, .videoEncode, .barrier:
      return false
    }
  }

  private static func positiveMeshThreadgroups(
    _ object: KMetalDispatchSize, _ mesh: KMetalDispatchSize
  ) -> Bool {
    positive(object) && positive(mesh)
  }

  private mutating func recordMeshDraw(
    pipeline: KMetalPipeline, shape: KMetalDispatchShape, grid: KMetalDispatchSize,
    threadsPerObjectThreadgroup: KMetalDispatchSize,
    threadsPerMeshThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = meshPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard Self.positiveMeshThreadgroups(threadsPerObjectThreadgroup, threadsPerMeshThreadgroup)
    else { return .invalidDraw }
    let draw = KMetalRecordedMeshDraw(
      shape: shape, grid: grid,
      threadsPerObjectThreadgroup: threadsPerObjectThreadgroup,
      threadsPerMeshThreadgroup: threadsPerMeshThreadgroup,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .meshDraw, destination: Self.emptyRange(), source: nil, value: 0, meshDraw: draw)
  }

  /// Record a mesh draw in whole threadgroups. A zero grid axis is an empty
  /// mesh draw, recorded exactly. Both threadgroup sizes must be positive
  /// on every axis. Encoding validates the live context, the render operation
  /// class and the mesh render pipeline of the same context, and freezes the
  /// pipeline facts; object payload layout, mesh output limits, resource
  /// bindings, render targets and hardware limits remain the family backend's
  /// validation.
  public mutating func drawMeshThreadgroups(
    pipeline: KMetalPipeline, threadgroupsPerGrid: KMetalDispatchSize,
    threadsPerObjectThreadgroup: KMetalDispatchSize,
    threadsPerMeshThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    return recordMeshDraw(
      pipeline: pipeline, shape: .threadgroups, grid: threadgroupsPerGrid,
      threadsPerObjectThreadgroup: threadsPerObjectThreadgroup,
      threadsPerMeshThreadgroup: threadsPerMeshThreadgroup,
      context: context, pipelines: pipelines)
  }

  /// Record a mesh draw whose grid is expressed in threads. Execution
  /// divides the exact grid into whole groups by the object threadgroup size
  /// when the pipeline has object work and by the mesh threadgroup size when
  /// it does not. The same validation and empty-draw rules as
  /// `drawMeshThreadgroups` apply.
  public mutating func drawMeshThreads(
    pipeline: KMetalPipeline, threadsPerGrid: KMetalDispatchSize,
    threadsPerObjectThreadgroup: KMetalDispatchSize,
    threadsPerMeshThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    return recordMeshDraw(
      pipeline: pipeline, shape: .threads, grid: threadsPerGrid,
      threadsPerObjectThreadgroup: threadsPerObjectThreadgroup,
      threadsPerMeshThreadgroup: threadsPerMeshThreadgroup,
      context: context, pipelines: pipelines)
  }

  private mutating func recordIndirectMeshDraw(
    pipeline: KMetalPipeline, description: KMetalPipelineDescription,
    threadsPerObjectThreadgroup: KMetalDispatchSize,
    threadsPerMeshThreadgroup: KMetalDispatchSize,
    arguments: KMetalBufferRange
  ) -> KMetalCommandRefusal? {
    guard arguments.address & 3 == 0 else { return .invalidDraw }
    let draw = KMetalRecordedIndirectMeshDraw(
      arguments: arguments,
      threadsPerObjectThreadgroup: threadsPerObjectThreadgroup,
      threadsPerMeshThreadgroup: threadsPerMeshThreadgroup,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .indirectMeshDraw, destination: Self.emptyRange(), source: nil, value: 0,
      indirectMeshDraw: draw)
  }

  /// Record an indirect mesh draw in whole threadgroups. When execution
  /// reaches the command the device reads three unsigned 32-bit threadgroup
  /// counts from `indirectOffset` of `indirectBuffer`; those bytes are
  /// execution-time data and are neither copied nor trusted here. Encoding
  /// validates the live context, render operation class, mesh render pipeline,
  /// positive object and mesh threadgroup sizes, and a naturally aligned
  /// 12-byte device-read range of one buffer of the same context.
  public mutating func drawMeshThreadgroups(
    pipeline: KMetalPipeline,
    indirectBuffer: KMetalBuffer, indirectOffset: UInt64,
    threadsPerObjectThreadgroup: KMetalDispatchSize,
    threadsPerMeshThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = meshPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard Self.positiveMeshThreadgroups(threadsPerObjectThreadgroup, threadsPerMeshThreadgroup)
    else { return .invalidDraw }
    guard
      let range = buffers.range(
        of: indirectBuffer, offset: indirectOffset, bytes: 12,
        access: KMetalBufferAccess.deviceRead, context: context)
    else { return .invalidRange }
    return recordIndirectMeshDraw(
      pipeline: pipeline, description: description,
      threadsPerObjectThreadgroup: threadsPerObjectThreadgroup,
      threadsPerMeshThreadgroup: threadsPerMeshThreadgroup, arguments: range)
  }

  /// Record an indirect mesh draw, naming its arguments by GPU address as
  /// KMetal's encoder does. The whole 12-byte range must resolve inside one
  /// device-read buffer of the asking context's address space, and its first
  /// GPU address must be 4-byte aligned.
  public mutating func drawMeshThreadgroups(
    pipeline: KMetalPipeline, indirectAddress: UInt64,
    threadsPerObjectThreadgroup: KMetalDispatchSize,
    threadsPerMeshThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    space: borrowing KMetalAddressAllocator, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = meshPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard Self.positiveMeshThreadgroups(threadsPerObjectThreadgroup, threadsPerMeshThreadgroup)
    else { return .invalidDraw }
    guard
      let range = buffers.range(
        at: indirectAddress, bytes: 12,
        access: KMetalBufferAccess.deviceRead, context: context, space: space)
    else { return .invalidRange }
    return recordIndirectMeshDraw(
      pipeline: pipeline, description: description,
      threadsPerObjectThreadgroup: threadsPerObjectThreadgroup,
      threadsPerMeshThreadgroup: threadsPerMeshThreadgroup, arguments: range)
  }

  private func renderPipelineDescription(
    _ pipeline: KMetalPipeline, context: borrowing KMetalContext,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalPipelineDescription? {
    guard
      let description = pipelines.resolve(pipeline, context: context),
      description.kind == .render, description.operation == KMetalOperation.render
    else { return nil }
    return description
  }

  private func meshPipelineDescription(
    _ pipeline: KMetalPipeline, context: borrowing KMetalContext,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalPipelineDescription? {
    guard
      let description = pipelines.resolve(pipeline, context: context),
      description.kind == .mesh, description.operation == KMetalOperation.render
    else { return nil }
    return description
  }

  private func admitsRenderWork(_ context: borrowing KMetalContext) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(KMetalOperation.render) else { return .missingOperationClass }
    return nil
  }

  /// Record a direct draw of `vertexCount` vertices starting at
  /// `vertexStart`, instanced `instanceCount` times from `baseInstance`,
  /// through the render pipeline `pipeline` (Tarwin.md sections 22.5, 22.6
  /// and 22.8). A zero vertex or instance count is an empty draw, recorded
  /// exactly. Vertex buffer bindings, render targets, family state and
  /// hardware limits are the family backend's command validation; encoding
  /// validates the live context, the render operation class and the render
  /// pipeline of the same context, and freezes the pipeline facts so
  /// execution never depends on a client reference that may close in flight.
  public mutating func drawPrimitives(
    pipeline: KMetalPipeline, primitive: KMetalPrimitiveKind,
    vertexStart: UInt64, vertexCount: UInt64, instanceCount: UInt64, baseInstance: UInt64,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = renderPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    let draw = KMetalRecordedDraw(
      primitive: primitive, vertexStart: vertexStart, vertexCount: vertexCount,
      instanceCount: instanceCount, baseInstance: baseInstance,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .draw, destination: Self.emptyRange(), source: nil, value: 0, draw: draw)
  }

  /// Record an indexed draw of `indexCount` indices of `index` width, read
  /// by the device from `indexBufferOffset` of `indexBuffer` and displaced by
  /// the signed `baseVertex`, instanced `instanceCount` times from
  /// `baseInstance`. The exact index byte count must be representable and
  /// resolve as a device-read range of one buffer of the same context, at a
  /// naturally aligned offset; a zero index count is an empty draw the device
  /// reads no index memory for. The same pipeline, context, family-resource
  /// and hardware validation rules as `drawPrimitives` apply. Commit
  /// revalidates the pipeline and the index memory and counts both, so
  /// neither can be reused while the device may still read the command.
  public mutating func drawIndexedPrimitives(
    pipeline: KMetalPipeline, primitive: KMetalPrimitiveKind,
    indexCount: UInt64, index: KMetalIndexKind,
    indexBuffer: KMetalBuffer, indexBufferOffset: UInt64, baseVertex: Int64,
    instanceCount: UInt64, baseInstance: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = renderPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    let width = indexCount.multipliedReportingOverflow(by: index.bytes)
    guard !width.overflow else { return .invalidDraw }
    let bytes = width.partialValue
    var indices = Self.emptyRange()
    if bytes != 0 {
      guard indexBufferOffset % index.bytes == 0 else { return .invalidDraw }
      guard
        let range = buffers.range(
          of: indexBuffer, offset: indexBufferOffset, bytes: bytes,
          access: KMetalBufferAccess.deviceRead, context: context)
      else { return .invalidRange }
      indices = range
    }
    let draw = KMetalRecordedIndexedDraw(
      primitive: primitive, indexCount: indexCount, index: index, indices: indices,
      baseVertex: baseVertex, instanceCount: instanceCount, baseInstance: baseInstance,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .indexedDraw, destination: Self.emptyRange(), source: nil, value: 0, indexedDraw: draw)
  }

  private mutating func recordIndirectDraw(
    pipeline: KMetalPipeline, description: KMetalPipelineDescription,
    primitive: KMetalPrimitiveKind, arguments: KMetalBufferRange
  ) -> KMetalCommandRefusal? {
    guard arguments.address & 3 == 0 else { return .invalidDraw }
    let draw = KMetalRecordedIndirectDraw(
      primitive: primitive, arguments: arguments,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .indirectDraw, destination: Self.emptyRange(), source: nil, value: 0,
      indirectDraw: draw)
  }

  /// Record an indirect draw. When execution reaches the command the device
  /// reads four unsigned 32-bit values from `indirectOffset` of
  /// `indirectBuffer`: vertex count, instance count, vertex start and base
  /// instance. Those bytes are execution-time data and are neither copied nor
  /// trusted here. Encoding validates the live context, the render operation
  /// class, the render pipeline of the same context, and a naturally aligned
  /// 16-byte device-read range of one buffer of that context. Family state,
  /// vertex bindings, render targets and hardware limits remain the family
  /// backend's validation.
  public mutating func drawPrimitives(
    pipeline: KMetalPipeline, primitive: KMetalPrimitiveKind,
    indirectBuffer: KMetalBuffer, indirectOffset: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = renderPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard
      let range = buffers.range(
        of: indirectBuffer, offset: indirectOffset, bytes: 16,
        access: KMetalBufferAccess.deviceRead, context: context)
    else { return .invalidRange }
    return recordIndirectDraw(
      pipeline: pipeline, description: description, primitive: primitive, arguments: range)
  }

  /// Record an indirect draw, naming its arguments by GPU address as
  /// KMetal's encoder does. The whole 16-byte range must resolve inside one
  /// device-read buffer of the asking context's address space, and its first
  /// GPU address must be 4-byte aligned.
  public mutating func drawPrimitives(
    pipeline: KMetalPipeline, primitive: KMetalPrimitiveKind, indirectAddress: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    space: borrowing KMetalAddressAllocator, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = renderPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard
      let range = buffers.range(
        at: indirectAddress, bytes: 16,
        access: KMetalBufferAccess.deviceRead, context: context, space: space)
    else { return .invalidRange }
    return recordIndirectDraw(
      pipeline: pipeline, description: description, primitive: primitive, arguments: range)
  }

  private mutating func recordIndirectIndexedDraw(
    pipeline: KMetalPipeline, description: KMetalPipelineDescription,
    primitive: KMetalPrimitiveKind, index: KMetalIndexKind,
    indices: KMetalBufferRange, arguments: KMetalBufferRange
  ) -> KMetalCommandRefusal? {
    guard arguments.address & 3 == 0 else { return .invalidDraw }
    let draw = KMetalRecordedIndirectIndexedDraw(
      primitive: primitive, index: index, indices: indices, arguments: arguments,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .indirectIndexedDraw, destination: Self.emptyRange(), source: nil, value: 0,
      indirectIndexedDraw: draw)
  }

  /// Record an indirect indexed draw. `indexBufferOffset` and
  /// `indexBufferBytes` declare the device-read extent of the index buffer;
  /// how much of it the device reads is the execution-time index count in
  /// the indirect arguments. The first index byte is naturally aligned to
  /// the index width. When execution reaches the command the device reads
  /// five 32-bit values from `indirectOffset` of `indirectBuffer`: unsigned
  /// index count, unsigned instance count, unsigned first index, signed base
  /// vertex and unsigned base instance. Encoding validates the context,
  /// pipeline and both exact memory ranges, never their contents.
  public mutating func drawIndexedPrimitives(
    pipeline: KMetalPipeline, primitive: KMetalPrimitiveKind, index: KMetalIndexKind,
    indexBuffer: KMetalBuffer, indexBufferOffset: UInt64, indexBufferBytes: UInt64,
    indirectBuffer: KMetalBuffer, indirectOffset: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = renderPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard indexBufferOffset % index.bytes == 0 else { return .invalidDraw }
    guard
      let indices = buffers.range(
        of: indexBuffer, offset: indexBufferOffset, bytes: indexBufferBytes,
        access: KMetalBufferAccess.deviceRead, context: context),
      let arguments = buffers.range(
        of: indirectBuffer, offset: indirectOffset, bytes: 20,
        access: KMetalBufferAccess.deviceRead, context: context)
    else { return .invalidRange }
    return recordIndirectIndexedDraw(
      pipeline: pipeline, description: description, primitive: primitive, index: index,
      indices: indices, arguments: arguments)
  }

  /// Record an indirect indexed draw, naming the index buffer and indirect
  /// arguments by GPU address as KMetal's encoder does. Both whole ranges
  /// must resolve inside device-read buffers of the asking context's address
  /// space; the first index address is naturally aligned to the index width
  /// and the first indirect-arguments address is 4-byte aligned.
  public mutating func drawIndexedPrimitives(
    pipeline: KMetalPipeline, primitive: KMetalPrimitiveKind, index: KMetalIndexKind,
    indexAddress: UInt64, indexBufferBytes: UInt64, indirectAddress: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
    space: borrowing KMetalAddressAllocator, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    if let refusal = admitsRenderWork(context) { return refusal }
    guard let description = renderPipelineDescription(pipeline, context: context, pipelines: pipelines)
    else { return .invalidPipeline }
    guard indexAddress % index.bytes == 0 else { return .invalidDraw }
    guard
      let indices = buffers.range(
        at: indexAddress, bytes: indexBufferBytes,
        access: KMetalBufferAccess.deviceRead, context: context, space: space),
      let arguments = buffers.range(
        at: indirectAddress, bytes: 20,
        access: KMetalBufferAccess.deviceRead, context: context, space: space)
    else { return .invalidRange }
    return recordIndirectIndexedDraw(
      pipeline: pipeline, description: description, primitive: primitive, index: index,
      indices: indices, arguments: arguments)
  }

  private static func validateAcceleratorBufferUses(
    of invocation: KMetalRecordedAcceleratorInvocation,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable
  ) -> Bool {
    guard buffers.resolve(invocation.parameters.buffer, context: context) != nil else { return false }
    for index in 0..<invocation.inputs.count {
      guard let range = invocation.inputs.ranges[index],
        buffers.resolve(range.buffer, context: context) != nil
      else { return false }
    }
    for index in 0..<invocation.outputs.count {
      guard let range = invocation.outputs.ranges[index],
        buffers.resolve(range.buffer, context: context) != nil
      else { return false }
    }
    if let scratch = invocation.scratch,
      buffers.resolve(scratch.buffer, context: context) == nil
    { return false }
    return true
  }

  private static func validateBufferUses(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    buffers: borrowing KMetalBufferTable
  ) -> Bool {
    if slot.kind == .barrier { return slot.barrier != nil }
    if slot.kind == .acceleratorInvoke {
      guard let invocation = slot.acceleratorInvocation else { return false }
      return validateAcceleratorBufferUses(of: invocation, context: context, buffers: buffers)
    }
    if slot.kind == .textureCopy || slot.kind == .mipmapGeneration { return true }
    if Self.isVideoWork(slot.kind) { return slot.videoOperation != nil }
    if slot.kind == .bufferTextureCopy {
      guard let copy = slot.bufferTextureCopy else { return false }
      return buffers.resolve(copy.buffer.buffer, context: context) != nil
    }
    if slot.kind == .dispatch || slot.kind == .draw || slot.kind == .meshDraw { return true }
    if slot.kind == .indirectMeshDraw {
      guard let draw = slot.indirectMeshDraw else { return false }
      return buffers.resolve(draw.arguments.buffer, context: context) != nil
    }
    if slot.kind == .indirectDispatch {
      guard let indirect = slot.indirectDispatch,
        buffers.resolve(indirect.arguments.buffer, context: context) != nil
      else { return false }
      return true
    }
    if slot.kind == .indexedDraw {
      guard let draw = slot.indexedDraw else { return false }
      if draw.indices.bytes == 0 { return true }
      return buffers.resolve(draw.indices.buffer, context: context) != nil
    }
    if slot.kind == .indirectDraw {
      guard let draw = slot.indirectDraw else { return false }
      return buffers.resolve(draw.arguments.buffer, context: context) != nil
    }
    if slot.kind == .indirectIndexedDraw {
      guard let draw = slot.indirectIndexedDraw else { return false }
      return buffers.resolve(draw.indices.buffer, context: context) != nil
        && buffers.resolve(draw.arguments.buffer, context: context) != nil
    }
    guard buffers.resolve(slot.destination.buffer, context: context) != nil else { return false }
    if let source = slot.source, buffers.resolve(source.buffer, context: context) == nil {
      return false
    }
    return true
  }

  private static func validatePipelineUse(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    pipelines: borrowing KMetalPipelineTable
  ) -> Bool {
    let pipeline: KMetalRecordedPipeline?
    let render: Bool
    switch slot.kind {
    case .dispatch:
      pipeline = slot.dispatch?.pipeline
      render = false
    case .indirectDispatch:
      pipeline = slot.indirectDispatch?.pipeline
      render = false
    case .draw:
      pipeline = slot.draw?.pipeline
      render = true
    case .indexedDraw:
      pipeline = slot.indexedDraw?.pipeline
      render = true
    case .indirectDraw:
      pipeline = slot.indirectDraw?.pipeline
      render = true
    case .indirectIndexedDraw:
      pipeline = slot.indirectIndexedDraw?.pipeline
      render = true
    case .meshDraw:
      pipeline = slot.meshDraw?.pipeline
      render = true
    case .indirectMeshDraw:
      pipeline = slot.indirectMeshDraw?.pipeline
      render = true
    case .acceleratorInvoke:
      pipeline = slot.acceleratorInvocation?.pipeline
      render = false
    case .fill, .copy, .textureCopy, .bufferTextureCopy, .mipmapGeneration,
      .videoDecode, .videoEncode, .barrier:
      return true
    }
    guard let pipeline,
      let description = pipelines.resolve(pipeline.ticket, context: context),
      pipeline.matches(description)
    else { return false }
    if render {
      let mesh = slot.kind == .meshDraw || slot.kind == .indirectMeshDraw
      guard description.kind == (mesh ? .mesh : .render),
        description.operation == KMetalOperation.render
      else { return false }
    } else {
      guard description.kind == .compute, description.operation == KMetalOperation.compute
      else { return false }
    }
    return true
  }

  private static func endAcceleratorBufferUses(
    of invocation: KMetalRecordedAcceleratorInvocation,
    buffers: inout KMetalBufferTable,
    parameters: Bool, inputs: Int, outputs: Int, scratch: Bool
  ) {
    if scratch, let range = invocation.scratch { buffers.endUse(range.buffer) }
    for index in 0..<outputs {
      if let range = invocation.outputs.ranges[index] { buffers.endUse(range.buffer) }
    }
    for index in 0..<inputs {
      if let range = invocation.inputs.ranges[index] { buffers.endUse(range.buffer) }
    }
    if parameters { buffers.endUse(invocation.parameters.buffer) }
  }

  private static func beginAcceleratorBufferUses(
    of invocation: KMetalRecordedAcceleratorInvocation,
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable
  ) -> Bool {
    guard buffers.beginUse(invocation.parameters.buffer, context: context) else { return false }
    var inputCount = 0
    while inputCount < invocation.inputs.count {
      guard let range = invocation.inputs.ranges[inputCount],
        buffers.beginUse(range.buffer, context: context)
      else {
        endAcceleratorBufferUses(
          of: invocation, buffers: &buffers, parameters: true,
          inputs: inputCount, outputs: 0, scratch: false)
        return false
      }
      inputCount += 1
    }
    var outputCount = 0
    while outputCount < invocation.outputs.count {
      guard let range = invocation.outputs.ranges[outputCount],
        buffers.beginUse(range.buffer, context: context)
      else {
        endAcceleratorBufferUses(
          of: invocation, buffers: &buffers, parameters: true,
          inputs: inputCount, outputs: outputCount, scratch: false)
        return false
      }
      outputCount += 1
    }
    if let scratch = invocation.scratch,
      !buffers.beginUse(scratch.buffer, context: context)
    {
      endAcceleratorBufferUses(
        of: invocation, buffers: &buffers, parameters: true,
        inputs: inputCount, outputs: outputCount, scratch: false)
      return false
    }
    return true
  }

  private static func beginBufferUses(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    buffers: inout KMetalBufferTable
  ) -> Bool {
    if slot.kind == .barrier { return slot.barrier != nil }
    if slot.kind == .acceleratorInvoke {
      guard let invocation = slot.acceleratorInvocation else { return false }
      return beginAcceleratorBufferUses(of: invocation, context: context, buffers: &buffers)
    }
    if slot.kind == .textureCopy || slot.kind == .mipmapGeneration { return true }
    if Self.isVideoWork(slot.kind) { return slot.videoOperation != nil }
    if slot.kind == .bufferTextureCopy {
      guard let copy = slot.bufferTextureCopy else { return false }
      return buffers.beginUse(copy.buffer.buffer, context: context)
    }
    if slot.kind == .dispatch || slot.kind == .draw || slot.kind == .meshDraw { return true }
    if slot.kind == .indirectMeshDraw {
      guard let draw = slot.indirectMeshDraw else { return false }
      return buffers.beginUse(draw.arguments.buffer, context: context)
    }
    if slot.kind == .indirectDispatch {
      guard let indirect = slot.indirectDispatch else { return false }
      return buffers.beginUse(indirect.arguments.buffer, context: context)
    }
    if slot.kind == .indexedDraw {
      guard let draw = slot.indexedDraw else { return false }
      if draw.indices.bytes == 0 { return true }
      return buffers.beginUse(draw.indices.buffer, context: context)
    }
    if slot.kind == .indirectDraw {
      guard let draw = slot.indirectDraw else { return false }
      return buffers.beginUse(draw.arguments.buffer, context: context)
    }
    if slot.kind == .indirectIndexedDraw {
      guard let draw = slot.indirectIndexedDraw else { return false }
      guard buffers.beginUse(draw.indices.buffer, context: context) else { return false }
      guard buffers.beginUse(draw.arguments.buffer, context: context) else {
        buffers.endUse(draw.indices.buffer)
        return false
      }
      return true
    }
    guard buffers.beginUse(slot.destination.buffer, context: context) else { return false }
    if let source = slot.source, !buffers.beginUse(source.buffer, context: context) {
      buffers.endUse(slot.destination.buffer)
      return false
    }
    return true
  }

  private static func endBufferUses(
    of slot: KMetalCommandSlot, buffers: inout KMetalBufferTable
  ) {
    if slot.kind == .barrier { return }
    if slot.kind == .acceleratorInvoke {
      if let invocation = slot.acceleratorInvocation {
        endAcceleratorBufferUses(
          of: invocation, buffers: &buffers, parameters: true,
          inputs: invocation.inputs.count, outputs: invocation.outputs.count,
          scratch: invocation.scratch != nil)
      }
      return
    }
    if slot.kind == .textureCopy || slot.kind == .mipmapGeneration { return }
    if Self.isVideoWork(slot.kind) { return }
    if slot.kind == .bufferTextureCopy {
      if let copy = slot.bufferTextureCopy { buffers.endUse(copy.buffer.buffer) }
      return
    }
    if slot.kind == .dispatch || slot.kind == .draw || slot.kind == .meshDraw { return }
    if slot.kind == .indirectMeshDraw {
      if let draw = slot.indirectMeshDraw { buffers.endUse(draw.arguments.buffer) }
      return
    }
    if slot.kind == .indirectDispatch {
      if let indirect = slot.indirectDispatch { buffers.endUse(indirect.arguments.buffer) }
      return
    }
    if slot.kind == .indexedDraw {
      if let draw = slot.indexedDraw, draw.indices.bytes != 0 {
        buffers.endUse(draw.indices.buffer)
      }
      return
    }
    if slot.kind == .indirectDraw {
      if let draw = slot.indirectDraw { buffers.endUse(draw.arguments.buffer) }
      return
    }
    if slot.kind == .indirectIndexedDraw {
      if let draw = slot.indirectIndexedDraw {
        buffers.endUse(draw.indices.buffer)
        buffers.endUse(draw.arguments.buffer)
      }
      return
    }
    buffers.endUse(slot.destination.buffer)
    if let source = slot.source { buffers.endUse(source.buffer) }
  }

  private static func beginPipelineUse(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    pipelines: inout KMetalPipelineTable
  ) -> Bool {
    let ticket: KMetalPipeline?
    switch slot.kind {
    case .dispatch:
      ticket = slot.dispatch?.pipeline.ticket
    case .indirectDispatch:
      ticket = slot.indirectDispatch?.pipeline.ticket
    case .draw:
      ticket = slot.draw?.pipeline.ticket
    case .indexedDraw:
      ticket = slot.indexedDraw?.pipeline.ticket
    case .indirectDraw:
      ticket = slot.indirectDraw?.pipeline.ticket
    case .indirectIndexedDraw:
      ticket = slot.indirectIndexedDraw?.pipeline.ticket
    case .meshDraw:
      ticket = slot.meshDraw?.pipeline.ticket
    case .indirectMeshDraw:
      ticket = slot.indirectMeshDraw?.pipeline.ticket
    case .acceleratorInvoke:
      ticket = slot.acceleratorInvocation?.pipeline.ticket
    case .fill, .copy, .textureCopy, .bufferTextureCopy, .mipmapGeneration,
      .videoDecode, .videoEncode, .barrier:
      return true
    }
    guard let ticket else { return false }
    return pipelines.beginUse(ticket, context: context)
  }

  private static func endPipelineUse(
    of slot: KMetalCommandSlot, pipelines: inout KMetalPipelineTable
  ) {
    if slot.kind == .dispatch, let dispatch = slot.dispatch {
      pipelines.endUse(dispatch.pipeline.ticket)
    } else if slot.kind == .indirectDispatch, let indirect = slot.indirectDispatch {
      pipelines.endUse(indirect.pipeline.ticket)
    } else if slot.kind == .draw, let draw = slot.draw {
      pipelines.endUse(draw.pipeline.ticket)
    } else if slot.kind == .indexedDraw, let draw = slot.indexedDraw {
      pipelines.endUse(draw.pipeline.ticket)
    } else if slot.kind == .indirectDraw, let draw = slot.indirectDraw {
      pipelines.endUse(draw.pipeline.ticket)
    } else if slot.kind == .indirectIndexedDraw, let draw = slot.indirectIndexedDraw {
      pipelines.endUse(draw.pipeline.ticket)
    } else if slot.kind == .meshDraw, let draw = slot.meshDraw {
      pipelines.endUse(draw.pipeline.ticket)
    } else if slot.kind == .indirectMeshDraw, let draw = slot.indirectMeshDraw {
      pipelines.endUse(draw.pipeline.ticket)
    } else if slot.kind == .acceleratorInvoke, let invocation = slot.acceleratorInvocation {
      pipelines.endUse(invocation.pipeline.ticket)
    }
  }

  private static func validateTextureUse(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    textures: borrowing KMetalTextureTable
  ) -> Bool {
    if Self.isVideoWork(slot.kind) { return slot.videoOperation != nil }
    if slot.kind == .mipmapGeneration {
      guard let generation = slot.mipmapGeneration,
        let description = textures.resolve(generation.texture.ticket, context: context),
        generation.texture.matches(description)
      else { return false }
      return description.permitsUsage(KMetalTextureUsage.blitSource)
        && description.permitsUsage(KMetalTextureUsage.blitDestination)
    }
    if slot.kind == .bufferTextureCopy {
      guard let copy = slot.bufferTextureCopy,
        let description = textures.resolve(copy.texture.ticket, context: context),
        copy.texture.matches(description)
      else { return false }
      switch copy.direction {
      case .bufferToTexture:
        return description.permitsUsage(KMetalTextureUsage.blitDestination)
      case .textureToBuffer:
        return description.permitsUsage(KMetalTextureUsage.blitSource)
          && description.usage & KMetalTextureUsage.protected == 0
      }
    }
    guard slot.kind == .textureCopy else { return true }
    guard let copy = slot.textureCopy,
      let source = textures.resolve(copy.source.ticket, context: context),
      copy.source.matches(source),
      let destination = textures.resolve(copy.destination.ticket, context: context),
      copy.destination.matches(destination),
      source.permitsUsage(KMetalTextureUsage.blitSource),
      destination.permitsUsage(KMetalTextureUsage.blitDestination)
    else { return false }
    return source.usage & KMetalTextureUsage.protected == 0
      || destination.usage & KMetalTextureUsage.protected != 0
  }

  private static func beginTextureUse(
    of slot: KMetalCommandSlot, textures: inout KMetalTextureTable
  ) -> Bool {
    if Self.isVideoWork(slot.kind) { return slot.videoOperation != nil }
    if slot.kind == .mipmapGeneration {
      guard let generation = slot.mipmapGeneration else { return false }
      return textures.retain(generation.texture.ticket)
    }
    if slot.kind == .bufferTextureCopy {
      guard let copy = slot.bufferTextureCopy else { return false }
      return textures.retain(copy.texture.ticket)
    }
    guard slot.kind == .textureCopy else { return true }
    guard let copy = slot.textureCopy else { return false }
    guard textures.retain(copy.source.ticket) else { return false }
    guard textures.retain(copy.destination.ticket) else {
      textures.release(copy.source.ticket)
      return false
    }
    return true
  }

  private static func endTextureUse(
    of slot: KMetalCommandSlot, textures: inout KMetalTextureTable
  ) {
    if Self.isVideoWork(slot.kind) { return }
    if slot.kind == .mipmapGeneration {
      guard let generation = slot.mipmapGeneration else { return }
      textures.release(generation.texture.ticket)
      return
    }
    if slot.kind == .bufferTextureCopy {
      guard let copy = slot.bufferTextureCopy else { return }
      textures.release(copy.texture.ticket)
      return
    }
    guard slot.kind == .textureCopy, let copy = slot.textureCopy else { return }
    textures.release(copy.destination.ticket)
    textures.release(copy.source.ticket)
  }

  private static func validateSessionUse(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable
  ) -> Bool {
    guard Self.isVideoWork(slot.kind) else { return true }
    guard let operation = slot.videoOperation,
      let description = sessions.resolve(operation.session.ticket, context: context),
      operation.session.matches(description)
    else { return false }
    switch slot.kind {
    case .videoDecode: return description.kind == .decode
    case .videoEncode: return description.kind == .encode
    default: return false
    }
  }

  private static func beginSessionUse(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    sessions: inout KMetalVideoSessionTable
  ) -> Bool {
    guard Self.isVideoWork(slot.kind), let operation = slot.videoOperation else { return true }
    return sessions.beginUse(operation.session.ticket, context: context)
  }

  private static func endSessionUse(
    of slot: KMetalCommandSlot, sessions: inout KMetalVideoSessionTable
  ) {
    guard Self.isVideoWork(slot.kind), let operation = slot.videoOperation else { return }
    sessions.endUse(operation.session.ticket)
  }

  private static func videoObjectCount(of operation: KMetalRecordedVideoOperation) -> Int {
    2 + operation.referenceCount + (operation.reconstruction == nil ? 0 : 1)
      + (operation.entropyState == nil ? 0 : 1)
  }

  private static func videoObject(
    at index: Int, of operation: KMetalRecordedVideoOperation
  ) -> KMetalRecordedVideoObject? {
    if index == 0 { return operation.bitstream.object }
    if index == 1 { return operation.output }
    let referenceIndex = index - 2
    if referenceIndex >= 0, referenceIndex < operation.referenceCount {
      return operation.references[referenceIndex]
    }
    var cursor = 2 + operation.referenceCount
    if index == cursor { return operation.reconstruction }
    if operation.reconstruction != nil { cursor += 1 }
    if index == cursor { return operation.entropyState }
    return nil
  }

  /// Revalidate every explicit object admission of one video command. The
  /// frozen description must compare equal as a whole; a resolved object with
  /// the right ticket but changed session, role, memory direction, format,
  /// protectedness or extent is not the object the command encoded.
  private static func validateVideoObjectUses(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    objects: borrowing KMetalVideoObjectTable
  ) -> Bool {
    guard Self.isVideoWork(slot.kind) else { return true }
    guard let operation = slot.videoOperation else { return false }
    let total = videoObjectCount(of: operation)
    for index in 0..<total {
      guard let object = videoObject(at: index, of: operation),
        let description = objects.resolve(object.ticket, context: context, sessions: sessions),
        object.matches(description), description.session == operation.session.ticket
      else { return false }
    }
    return true
  }

  private static func endVideoObjectUses(
    of operation: KMetalRecordedVideoOperation, count: Int,
    objects: inout KMetalVideoObjectTable
  ) {
    for index in 0..<count {
      if let object = videoObject(at: index, of: operation) {
        objects.endUse(object.ticket)
      }
    }
  }

  private static func beginVideoObjectUses(
    of operation: KMetalRecordedVideoOperation, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    objects: inout KMetalVideoObjectTable
  ) -> Bool {
    let total = videoObjectCount(of: operation)
    var counted = 0
    while counted < total {
      guard let object = videoObject(at: counted, of: operation),
        objects.beginUse(object.ticket, context: context, sessions: sessions)
      else {
        endVideoObjectUses(of: operation, count: counted, objects: &objects)
        return false
      }
      counted += 1
    }
    return true
  }

  private static func beginVideoObjectUse(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    sessions: borrowing KMetalVideoSessionTable,
    objects: inout KMetalVideoObjectTable
  ) -> Bool {
    guard Self.isVideoWork(slot.kind) else { return true }
    guard let operation = slot.videoOperation else { return false }
    return beginVideoObjectUses(
      of: operation, context: context, sessions: sessions, objects: &objects)
  }

  private static func endVideoObjectUse(
    of slot: KMetalCommandSlot, objects: inout KMetalVideoObjectTable
  ) {
    guard Self.isVideoWork(slot.kind), let operation = slot.videoOperation else { return }
    endVideoObjectUses(
      of: operation, count: videoObjectCount(of: operation), objects: &objects)
  }

  /// Submit explicitly (Tarwin.md section 22.8 rule 1) a batch with no
  /// dispatch, draw or texture work. Every buffer a recorded command names is
  /// validated again against the live context and epoch — nothing submitted
  /// earlier is trusted — and then counts one use for each command that names
  /// it, so its memory cannot leave while the device may still hold the
  /// command. False, with nothing counted, when the context no longer admits
  /// work, any buffer stopped resolving, or the batch contains a dispatch,
  /// draw or texture work; such a batch is never partially submitted.
  public mutating func commit(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable
  ) -> Bool {
    guard !committed, !finished, count != 0, admits(context) == nil, !recordsPipelineWork(),
      !recordsTextureWork(), !recordsVideoWork()
    else { return false }
    for index in 0..<count where !Self.validateBufferUses(
      of: slots[index], context: context, buffers: buffers)
    {
      return false
    }
    // Counting cannot fail for a buffer that just resolved in the same
    // context, except at the use count's limit. Roll back rather than leave
    // a use counted for work never published.
    var counted = 0
    while counted < count,
      Self.beginBufferUses(of: slots[counted], context: context, buffers: &buffers)
    {
      counted += 1
    }
    guard counted == count else {
      for index in 0..<counted { Self.endBufferUses(of: slots[index], buffers: &buffers) }
      return false
    }
    committed = true
    return true
  }

  /// Submit explicitly a batch that may contain compute dispatches and
  /// draws but no texture work. Every buffer and pipeline is revalidated
  /// against the live context and epoch, then counted once per command that
  /// names it. The frozen dispatch and draw facts must still be exactly what
  /// the live pipeline admission resolves to. False with nothing counted when
  /// any object stopped resolving; the batch is never partially submitted.
  public mutating func commit(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable,
    pipelines: inout KMetalPipelineTable
  ) -> Bool {
    guard !committed, !finished, count != 0, admits(context) == nil, !recordsTextureWork(),
      !recordsVideoWork()
    else { return false }
    for index in 0..<count {
      let slot = slots[index]
      guard
        Self.validateBufferUses(of: slot, context: context, buffers: buffers),
        Self.validatePipelineUse(of: slot, context: context, pipelines: pipelines)
      else { return false }
    }
    var counted = 0
    var failed = false
    while counted < count, !failed {
      let slot = slots[counted]
      if Self.beginBufferUses(of: slot, context: context, buffers: &buffers) {
        if Self.beginPipelineUse(of: slot, context: context, pipelines: &pipelines) {
          counted += 1
        } else {
          Self.endBufferUses(of: slot, buffers: &buffers)
          failed = true
        }
      } else {
        failed = true
      }
    }
    guard !failed else {
      for index in 0..<counted {
        let slot = slots[index]
        Self.endPipelineUse(of: slot, pipelines: &pipelines)
        Self.endBufferUses(of: slot, buffers: &buffers)
      }
      return false
    }
    committed = true
    return true
  }

  /// Submit explicitly a batch with no dispatch or draw that may contain
  /// texture work. Buffers and textures are revalidated, then each object
  /// is counted once per command that names it; failure rolls every counted
  /// use back, so the batch is never partially submitted.
  public mutating func commit(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable
  ) -> Bool {
    guard !committed, !finished, count != 0, admits(context) == nil, !recordsPipelineWork(),
      !recordsVideoWork()
    else { return false }
    for index in 0..<count {
      let slot = slots[index]
      guard
        Self.validateBufferUses(of: slot, context: context, buffers: buffers),
        Self.validateTextureUse(of: slot, context: context, textures: textures)
      else { return false }
    }
    var counted = 0
    var failed = false
    while counted < count, !failed {
      let slot = slots[counted]
      if Self.beginBufferUses(of: slot, context: context, buffers: &buffers) {
        if Self.beginTextureUse(of: slot, textures: &textures) {
          counted += 1
        } else {
          Self.endBufferUses(of: slot, buffers: &buffers)
          failed = true
        }
      } else {
        failed = true
      }
    }
    guard !failed else {
      for index in 0..<counted {
        let slot = slots[index]
        Self.endTextureUse(of: slot, textures: &textures)
        Self.endBufferUses(of: slot, buffers: &buffers)
      }
      return false
    }
    committed = true
    return true
  }

  /// Submit explicitly a batch that may contain compute dispatches, draws
  /// and texture work. Every object is revalidated and counted once per
  /// command that names it; the frozen texture and pipeline facts must still
  /// be exactly what live admission resolves to.
  public mutating func commit(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable, pipelines: inout KMetalPipelineTable
  ) -> Bool {
    guard !committed, !finished, count != 0, admits(context) == nil, !recordsVideoWork()
    else { return false }
    for index in 0..<count {
      let slot = slots[index]
      guard
        Self.validateBufferUses(of: slot, context: context, buffers: buffers),
        Self.validatePipelineUse(of: slot, context: context, pipelines: pipelines),
        Self.validateTextureUse(of: slot, context: context, textures: textures)
      else { return false }
    }
    var counted = 0
    var failed = false
    while counted < count, !failed {
      let slot = slots[counted]
      if Self.beginBufferUses(of: slot, context: context, buffers: &buffers) {
        if Self.beginTextureUse(of: slot, textures: &textures) {
          if Self.beginPipelineUse(of: slot, context: context, pipelines: &pipelines) {
            counted += 1
          } else {
            Self.endTextureUse(of: slot, textures: &textures)
            Self.endBufferUses(of: slot, buffers: &buffers)
            failed = true
          }
        } else {
          Self.endBufferUses(of: slot, buffers: &buffers)
          failed = true
        }
      } else {
        failed = true
      }
    }
    guard !failed else {
      for index in 0..<counted {
        let slot = slots[index]
        Self.endPipelineUse(of: slot, pipelines: &pipelines)
        Self.endTextureUse(of: slot, textures: &textures)
        Self.endBufferUses(of: slot, buffers: &buffers)
      }
      return false
    }
    committed = true
    return true
  }

  /// Submit explicitly a batch that may contain video decode or encode
  /// operations beside any other work: the only form a batch containing
  /// video work commits through (Tarwin.md sections 22.8 rule 1 and
  /// 22.11). Every ordinary buffer, texture and pipeline, the session and
  /// every explicit video object admission is revalidated against the live
  /// context and epoch, then counted once per command that names it. False
  /// with nothing counted when any object stopped resolving; the batch is
  /// never partially submitted.
  public mutating func commit(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable, pipelines: inout KMetalPipelineTable,
    sessions: inout KMetalVideoSessionTable,
    objects: inout KMetalVideoObjectTable
  ) -> Bool {
    guard !committed, !finished, count != 0, admits(context) == nil else { return false }
    for index in 0..<count {
      let slot = slots[index]
      guard
        Self.validateBufferUses(of: slot, context: context, buffers: buffers),
        Self.validatePipelineUse(of: slot, context: context, pipelines: pipelines),
        Self.validateTextureUse(of: slot, context: context, textures: textures),
        Self.validateSessionUse(of: slot, context: context, sessions: sessions),
        Self.validateVideoObjectUses(
          of: slot, context: context, sessions: sessions, objects: objects)
      else { return false }
    }
    var counted = 0
    var failed = false
    while counted < count, !failed {
      let slot = slots[counted]
      if Self.beginBufferUses(of: slot, context: context, buffers: &buffers) {
        if Self.beginTextureUse(of: slot, textures: &textures) {
          if Self.beginPipelineUse(of: slot, context: context, pipelines: &pipelines) {
            if Self.beginSessionUse(of: slot, context: context, sessions: &sessions) {
              if Self.beginVideoObjectUse(
                of: slot, context: context, sessions: sessions, objects: &objects)
              {
                counted += 1
              } else {
                Self.endSessionUse(of: slot, sessions: &sessions)
                Self.endPipelineUse(of: slot, pipelines: &pipelines)
                Self.endTextureUse(of: slot, textures: &textures)
                Self.endBufferUses(of: slot, buffers: &buffers)
                failed = true
              }
            } else {
              Self.endPipelineUse(of: slot, pipelines: &pipelines)
              Self.endTextureUse(of: slot, textures: &textures)
              Self.endBufferUses(of: slot, buffers: &buffers)
              failed = true
            }
          } else {
            Self.endTextureUse(of: slot, textures: &textures)
            Self.endBufferUses(of: slot, buffers: &buffers)
            failed = true
          }
        } else {
          Self.endBufferUses(of: slot, buffers: &buffers)
          failed = true
        }
      } else {
        failed = true
      }
    }
    guard !failed else {
      for index in 0..<counted {
        let slot = slots[index]
        Self.endVideoObjectUse(of: slot, objects: &objects)
        Self.endSessionUse(of: slot, sessions: &sessions)
        Self.endPipelineUse(of: slot, pipelines: &pipelines)
        Self.endTextureUse(of: slot, textures: &textures)
        Self.endBufferUses(of: slot, buffers: &buffers)
      }
      return false
    }
    committed = true
    return true
  }

  /// Abandon an uncommitted buffer: its records are dropped and the storage
  /// is free for another buffer. Nothing was counted, so nothing ends. False
  /// for a committed batch, whose records the executor still reads; that
  /// batch leaves only through `finish`.
  public mutating func discard() -> Bool {
    guard !committed, !finished else { return false }
    for index in 0..<count { slots[index].live = false }
    count = 0
    return true
  }

  /// The executor's report that exactly this batch completed or was
  /// discarded: every buffer use `commit` counted ends (Tarwin.md section
  /// 22.6 rule 1). False when the buffer was never committed, was finished
  /// before, or contains a dispatch, draw or texture work; such a batch must
  /// finish through the form accounting for every object it names.
  public mutating func finish(buffers: inout KMetalBufferTable) -> Bool {
    guard committed, !finished, executionUses == 0, !recordsPipelineWork(), !recordsTextureWork(),
      !recordsVideoWork()
    else { return false }
    finished = true
    for index in 0..<count {
      Self.endBufferUses(of: slots[index], buffers: &buffers)
      slots[index].live = false
    }
    return true
  }

  /// The executor's report for a batch committed with pipeline accounting:
  /// every buffer and pipeline use ends exactly once. A batch containing
  /// texture work must finish through a texture-aware form.
  public mutating func finish(
    buffers: inout KMetalBufferTable, pipelines: inout KMetalPipelineTable
  ) -> Bool {
    guard committed, !finished, executionUses == 0, !recordsTextureWork(), !recordsVideoWork()
    else { return false }
    finished = true
    for index in 0..<count {
      let slot = slots[index]
      Self.endPipelineUse(of: slot, pipelines: &pipelines)
      Self.endBufferUses(of: slot, buffers: &buffers)
      slots[index].live = false
    }
    return true
  }

  /// The executor's report for a batch committed with texture accounting:
  /// every buffer and texture use ends exactly once.
  public mutating func finish(
    buffers: inout KMetalBufferTable, textures: inout KMetalTextureTable
  ) -> Bool {
    guard committed, !finished, executionUses == 0, !recordsPipelineWork(), !recordsVideoWork()
    else { return false }
    finished = true
    for index in 0..<count {
      let slot = slots[index]
      Self.endTextureUse(of: slot, textures: &textures)
      Self.endBufferUses(of: slot, buffers: &buffers)
      slots[index].live = false
    }
    return true
  }

  /// The executor's report for a batch committed with texture and pipeline
  /// accounting: every buffer, texture and pipeline use ends exactly once.
  public mutating func finish(
    buffers: inout KMetalBufferTable, textures: inout KMetalTextureTable,
    pipelines: inout KMetalPipelineTable
  ) -> Bool {
    guard committed, !finished, executionUses == 0, !recordsVideoWork() else { return false }
    finished = true
    for index in 0..<count {
      let slot = slots[index]
      Self.endPipelineUse(of: slot, pipelines: &pipelines)
      Self.endTextureUse(of: slot, textures: &textures)
      Self.endBufferUses(of: slot, buffers: &buffers)
      slots[index].live = false
    }
    return true
  }

  /// The executor's report for a batch committed through the object-aware
  /// video form: every ordinary object, video session and explicit video
  /// object use ends exactly once, so closed admissions drain only when the
  /// device no longer names them (Tarwin.md sections 22.6 rule 1 and 22.11).
  public mutating func finish(
    buffers: inout KMetalBufferTable, textures: inout KMetalTextureTable,
    pipelines: inout KMetalPipelineTable, sessions: inout KMetalVideoSessionTable,
    objects: inout KMetalVideoObjectTable
  ) -> Bool {
    guard committed, !finished, executionUses == 0 else { return false }
    finished = true
    for index in 0..<count {
      let slot = slots[index]
      Self.endVideoObjectUse(of: slot, objects: &objects)
      Self.endSessionUse(of: slot, sessions: &sessions)
      Self.endPipelineUse(of: slot, pipelines: &pipelines)
      Self.endTextureUse(of: slot, textures: &textures)
      Self.endBufferUses(of: slot, buffers: &buffers)
      slots[index].live = false
    }
    return true
  }
}
