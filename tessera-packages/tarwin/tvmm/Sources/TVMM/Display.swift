public struct PixelRect {
  public let x: UInt64
  public let y: UInt64
  public let width: UInt64
  public let height: UInt64

  public init(x: UInt64, y: UInt64, width: UInt64, height: UInt64) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
}
public struct Scanout {
  public let width: UInt64
  public let height: UInt64
  public let surface: UInt64
  /// The VESA EDID blob this scanout's display reports, empty when the
  /// display carries no EDID data. virtio's response field holds at most
  /// 1024 bytes. The scanout configuration is fixed at construction, so the
  /// blob is fixed with it; a host display change is a new device generation
  /// exactly as a changed resolution is.
  public let edid: [UInt8]

  public init(width: UInt64, height: UInt64, surface: UInt64, edid: [UInt8] = []) {
    self.width = width
    self.height = height
    self.surface = surface
    self.edid = edid
  }
}
public struct ImageResource {
  public let id: UInt64
  public let image: UInt64
  public let width: UInt64
  public let height: UInt64
  public internal(set) var pinned: UInt64
  public internal(set) var backingBytes: UInt64

  public init(
    id: UInt64, image: UInt64, width: UInt64, height: UInt64, pinned: UInt64, backingBytes: UInt64
  ) {
    self.id = id
    self.image = image
    self.width = width
    self.height = height
    self.pinned = pinned
    self.backingBytes = backingBytes
  }
}
func pixelRect(_ bytes: [UInt8]) -> PixelRect {
  return PixelRect(
    x: vword(bytes, 24, 4), y: vword(bytes, 28, 4), width: vword(bytes, 32, 4),
    height: vword(bytes, 36, 4))
}
func covered(_ r: PixelRect, _ image: ImageResource) -> Bool {
  return r.width != 0 && r.height != 0 && r.x < image.width && r.width <= image.width - r.x
    && r.y < image.height && r.height <= image.height - r.y
}
func little(_ out: inout [UInt8], _ n: UInt64, _ width: Int) {
  for i in 0..<width { out.append(UInt8((n >> UInt64(8 * i)) & 255)) }
}
func gpuReply(_ status: UInt64, _ command: [UInt8]) -> [UInt8] {
  var out: [UInt8] = []
  little(&out, status, 4)
  let fence = vword(command, 4, 4) & 1
  little(&out, fence, 4)
  little(&out, fence == 0 ? UInt64(0) : vword(command, 8, 8), 8)
  little(&out, 0, 8)
  return out
}

// A separately sandboxed device instance per guest. Host image IDs and surface
// handles never appear on the wire. Callbacks return only AFTER completion;
// the reply then echoes the request's fence. Destruction drains scanout users.
public struct DisplayController {
  public let limit: UInt64
  public let maxImages: Int
  public let outputs: [Scanout]
  public internal(set) var charged: UInt64 = 0
  public internal(set) var images: [ImageResource] = []
  /// Whether a scanout or cursor command has committed state in the host
  /// display service. Only a successful scanout to an existing image or a
  /// successful cursor update or move sets it: disabling a scanout is the
  /// initial state and a refused command commits nothing. Once set it stays
  /// set, because nothing the guest can later do proves the service's half
  /// returned to exactly that state.
  public internal(set) var hostDisplayStateCommitted = false
  private var imageIndex: [UInt64: Int] = [:]

  public init(limit: UInt64, maxImages: Int, outputs: [Scanout]) {
    self.limit = limit
    self.maxImages = maxImages
    self.outputs = outputs
  }

  /// Constant-work resource lookup. The array remains private implementation
  /// state; callers must never scan it proportional to guest image history.
  public func image(_ id: UInt64) -> ImageResource? {
    guard let index = imageIndex[id], index < images.count, images[index].id == id
    else { return nil }
    return images[index]
  }

  /// `edidNegotiated` is the transport's VIRTIO_GPU_F_EDID answer: without
  /// the feature GET_EDID is an unrecognized command like any other.
  public mutating func control(
    _ cmd: [UInt8], _ space: UInt64, _ ram: GuestAperture,
    _ allocate: (UInt64, UInt64, UInt64) -> UInt64, _ destroy: (UInt64) -> Bool,
    _ pin: ([Segment]) -> UInt64, _ unpin: (UInt64) -> Void,
    _ transfer: (UInt64, UInt64, UInt64, PixelRect) -> Bool, _ flush: (UInt64, PixelRect) -> Bool,
    _ scanout: (UInt64, UInt64, PixelRect) -> Bool, edidNegotiated: Bool = false
  ) -> [UInt8]? {
    if cmd.count < 24 || space < 24 { return .none }
    if vword(cmd, 4, 4) > 1 || vword(cmd, 16, 4) != 0 { return .some(gpuReply(0x1205, cmd)) }
    let op = vword(cmd, 0, 4)
    if op == 0x100 {
      if cmd.count != 24 || space < 408 || outputs.count > 16 {
        return .some(gpuReply(0x1205, cmd))
      }
      var out = gpuReply(0x1101, cmd)
      for i in 0..<16 {
        little(&out, 0, 8)
        if i < outputs.count && outputs[i].surface != 0 {
          little(&out, outputs[i].width, 4)
          little(&out, outputs[i].height, 4)
          little(&out, 1, 4)
          little(&out, 0, 4)
        } else {
          little(&out, 0, 8)
          little(&out, 0, 8)
        }
      }
      return .some(out)
    }
    if op == 0x010a {
      // VIRTIO_GPU_CMD_GET_EDID is an architecturally assigned command
      // number. A device that did not negotiate the feature does not
      // implement it, so the answer is the same unrecognized-command error
      // as any other unsupported operation rather than a resource error an
      // accidental scanout-as-resource-id collision would invent.
      if !edidNegotiated { return .some(gpuReply(0x1200, cmd)) }
      // struct virtio_gpu_get_edid is the header,
      // a scanout number and a zero reserved word. struct
      // virtio_gpu_resp_edid is fixed-width — 24 header bytes, the size and
      // padding words and the 1024-byte EDID field — so a writable side
      // that cannot hold the whole structure is a malformed request exactly
      // as a short display-info answer is. A scanout whose display carries
      // no EDID data answers an empty blob rather than an error, because
      // virtio defines no error for a display without EDID information.
      if cmd.count != 32 || vword(cmd, 28, 4) != 0 || space < 1056 {
        return .some(gpuReply(0x1205, cmd))
      }
      let slot = vword(cmd, 24, 4)
      if slot >= UInt64(outputs.count) { return .some(gpuReply(0x1202, cmd)) }
      // The device initializer refuses an oversized blob; a controller
      // composed by hand cannot produce a wire-invalid response through one
      // either, so the answer carries at most the structure's 1024 bytes.
      let blob = Array(outputs[Int(slot)].edid.prefix(1024))
      var out = gpuReply(0x1104, cmd)
      little(&out, UInt64(blob.count), 4)
      little(&out, 0, 4)
      out += blob
      out += [UInt8](repeating: 0, count: 1024 - blob.count)
      return .some(out)
    }
    if cmd.count < 32 { return .some(gpuReply(0x1205, cmd)) }
    var id = vword(cmd, 24, 4)
    if op == 0x103 || op == 0x104 || op == 0x105 {
      if cmd.count != (op == 0x105 ? 56 : 48) { return .some(gpuReply(0x1205, cmd)) }
      id = vword(cmd, op == 0x105 ? 48 : (op == 0x103 ? 44 : 40), 4)
    }
    if let indexed = imageIndex[id] {
      // The index is private invariant state; inconsistency means memory
      // corruption or a module-internal mutation bug. Fail closed rather
      // than operating on the wrong image.
      guard indexed < images.count && images[indexed].id == id else {
        return .some(gpuReply(0x1200, cmd))
      }
    }
    let found = imageIndex[id] ?? images.count
    if op == 0x101 {
      if cmd.count != 40 || found < images.count || id == 0 { return .some(gpuReply(0x1205, cmd)) }
      let fmt = vword(cmd, 28, 4)
      let w = vword(cmd, 32, 4)
      let h = vword(cmd, 36, 4)
      if (fmt < 1 || (fmt > 4 && fmt != 67 && fmt != 68 && fmt != 121 && fmt != 134))
        || w == 0 || h == 0 || w > 16384 || h > 16384
      {
        return .some(gpuReply(0x1205, cmd))
      }
      if images.count >= maxImages || w > (limit - charged) / 4 / h {
        return .some(gpuReply(0x1201, cmd))
      }
      let image = allocate(fmt, w, h)
      if image == 0 { return .some(gpuReply(0x1201, cmd)) }
      imageIndex[id] = images.count
      images.append(
        ImageResource(id: id, image: image, width: w, height: h, pinned: 0, backingBytes: 0))
      charged += w * h * 4
    } else if op == 0x103 {
      let slot = vword(cmd, 40, 4)
      if slot >= UInt64(outputs.count) { return .some(gpuReply(0x1202, cmd)) }
      let rect = pixelRect(cmd)
      if id != 0 && (found == images.count || !covered(rect, images[found])) {
        return .some(gpuReply(0x1205, cmd))
      }
      let handle = id == 0 ? UInt64(0) : images[found].image
      if !scanout(outputs[Int(slot)].surface, handle, rect) { return .some(gpuReply(0x1200, cmd)) }
      if id != 0 { hostDisplayStateCommitted = true }
    } else {
      if found == images.count { return .some(gpuReply(0x1203, cmd)) }
      let image = images[found]
      if op == 0x102 {
        if cmd.count != 32 || !destroy(image.image) { return .some(gpuReply(0x1200, cmd)) }
        if image.pinned != 0 { unpin(image.pinned) }
        let last = images.count - 1
        if found != last {
          images[found] = images[last]
          imageIndex[images[found].id] = found
        }
        images.removeLast()
        imageIndex.removeValue(forKey: id)
        charged -= image.width * image.height * 4
      } else if op == 0x106 {
        let n = vword(cmd, 28, 4)
        if image.pinned != 0 || n == 0 || n > 16384 || UInt64(cmd.count) != 32 + n * 16 {
          return .some(gpuReply(0x1205, cmd))
        }
        var spans: [Segment] = []
        var bytes: UInt64 = 0
        for i in 0..<Int(n) {
          let base = vword(cmd, 32 + i * 16, 8)
          let len = vword(cmd, 40 + i * 16, 4)
          if len == 0 || !containsSpan(ram, base, len) { return .some(gpuReply(0x1205, cmd)) }
          bytes += len
          spans.append(Segment(address: base, length: len, writable: false))
        }
        let token = pin(spans)
        if token == 0 { return .some(gpuReply(0x1201, cmd)) }
        images[found].pinned = token
        images[found].backingBytes = bytes
      } else if op == 0x107 {
        if cmd.count != 32 || image.pinned == 0 { return .some(gpuReply(0x1205, cmd)) }
        unpin(image.pinned)
        images[found].pinned = 0
        images[found].backingBytes = 0
      } else if op == 0x104 || op == 0x105 {
        let rect = pixelRect(cmd)
        if !covered(rect, image) { return .some(gpuReply(0x1205, cmd)) }
        if op == 0x105 {
          let offset = vword(cmd, 40, 8)
          let bytes = ((rect.height - 1) * image.width + rect.width) * 4
          if image.pinned == 0 || offset > image.backingBytes || bytes > image.backingBytes - offset
            || !transfer(image.image, image.pinned, offset, rect)
          {
            return .some(gpuReply(0x1205, cmd))
          }
        } else if !flush(image.image, rect) {
          return .some(gpuReply(0x1200, cmd))
        }
      } else {
        return .some(gpuReply(0x1200, cmd))
      }
    }
    return .some(gpuReply(0x1100, cmd))
  }
}
