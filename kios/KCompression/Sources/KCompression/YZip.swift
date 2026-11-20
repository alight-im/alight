/// yzip: the platform's lossless image codec (private `yzip_*` exports).
///
/// An image has 1-4 planes (by format) of 8-16 bit samples. A payload is an
/// 18-byte header plus 10 bytes per plane, then either
///
/// - `YZP0`: the per-plane context tables as one bitstream, then every plane's
///   slices (row-major tiles), each a little-endian u32 size and the slice
///   bytes produced by `YZipPlaneCoder`; or
/// - `YZPM`: for images of 6M samples or more, the concatenated `YZP0`
///   payloads of row-major tiles of the image.
///
/// Header: u32 total size, u16 header size, u16 table size, magic, u32
/// identifier, u8 format, u8 plane count; per plane u16 width, height, slice
/// width, slice height, u8 bits per sample, u8 components. Slices aim at 24
/// per plane: the longer side is divided by 3, then three times by 2, and
/// the result rounded up to a multiple of 8 (at least 64, at most the plane).
///
/// The platform runs slices in parallel; this implementation codes them
/// serially, which produces identical bytes.

private let magicSingle: UInt32 = 0x3050_5A59  // "YZP0"
private let magicTiled: UInt32 = 0x4D50_5A59  // "YZPM"
private let tiledThreshold = 0x60_0000

/// An image: geometry plus caller-owned plane buffers.
public final class YZipImage {
    public struct Plane {
        public var data: UnsafeMutableRawPointer?
        public var bytesPerRow: Int
        public var width: Int
        public var height: Int
        public var bits: Int
    }

    public var identifier: UInt32 = 0
    public let format: Int
    public internal(set) var planes: [Plane]
    /// The depth exactly as requested. The platform validates only its low
    /// byte (`bits`) but keeps all 32 bits: the descriptor reports them, the
    /// payload bound computes with them and decoding compares them against
    /// the payload's 8-bit depth.
    public let requestedBits: UInt32

    init?(width: Int, height: Int, bits: Int, format: Int, requestedBits: UInt32? = nil) {
        guard YZipPixelFormat.invalidReason(format: format, width: width, height: height, bits: bits) == nil else {
            return nil
        }
        self.format = format
        self.requestedBits = requestedBits ?? UInt32(bits)
        planes = (0..<YZipPixelFormat.planeCount(format)).map { plane in
            let planeWidth = width >> YZipPixelFormat.widthShift(format, plane: plane)
            let planeHeight = height >> YZipPixelFormat.heightShift(format, plane: plane)
            return Plane(
                data: nil,
                bytesPerRow: YZipPixelFormat.bytesPerPixel(format, bits: bits, plane: plane) * planeWidth,
                width: planeWidth, height: planeHeight, bits: bits)
        }
    }

    var bits: Int { planes[0].bits }
    var totalBytes: Int { planes.reduce(0) { $0 + $1.bytesPerRow * $1.height } }

    var isEncodable: Bool {
        planes.count == YZipPixelFormat.planeCount(format)
            && YZipPixelFormat.invalidReason(format: format, width: planes[0].width, height: planes[0].height, bits: bits) == nil
            && planes.allSatisfy { $0.data != nil }
    }

    /// A view of the rectangle at (`x`, `y`) sharing this image's buffers.
    func rectangle(x: Int, y: Int, width: Int, height: Int) -> YZipImage? {
        guard let sub = YZipImage(width: width, height: height, bits: bits, format: format, requestedBits: requestedBits)
        else { return nil }
        for plane in planes.indices {
            let source = planes[plane]
            let bytesPerPixel = YZipPixelFormat.bytesPerPixel(format, bits: source.bits, plane: plane)
            sub.planes[plane].bytesPerRow = source.bytesPerRow
            let column = x >> YZipPixelFormat.widthShift(format, plane: plane)
            let row = y >> YZipPixelFormat.heightShift(format, plane: plane)
            sub.planes[plane].data = source.data.map { $0 + bytesPerPixel * column + source.bytesPerRow * row }
        }
        return sub
    }
}

/// Codec options. Flag value 1 requests serial slice processing on the
/// platform; slices are always coded serially here.
public final class YZipCodec {
    public let serial: Bool

    init(flags: UInt32) {
        serial = flags == 1
    }
}

// MARK: - Header

struct YZipHeader {
    struct Plane {
        var width: Int, height: Int, sliceWidth: Int, sliceHeight: Int, bits: Int, components: Int
    }

    var totalSize: Int
    var headerSize: Int
    var tableSize: Int
    var magic: UInt32
    var identifier: UInt32
    var format: Int
    var planes: [Plane]

    static func size(planes: Int) -> Int { 18 + 10 * planes }

    /// Parses and validates a payload header, as `header_fetch_from_payload`.
    init?(_ bytes: UnsafeRawBufferPointer) {
        guard bytes.count >= 18 else { return nil }
        let planeCount = Int(bytes[0x11])
        let minimum = Self.size(planes: planeCount)
        guard bytes.count >= minimum else { return nil }
        totalSize = Int(load32(bytes, 0))
        headerSize = Int(bytes.loadUnaligned(fromByteOffset: 4, as: UInt16.self))
        tableSize = Int(bytes.loadUnaligned(fromByteOffset: 6, as: UInt16.self))
        guard bytes.count >= totalSize, totalSize > headerSize + tableSize, minimum <= headerSize else { return nil }
        magic = load32(bytes, 8)
        guard magic == magicSingle || magic == magicTiled, planeCount != 0 else { return nil }
        identifier = load32(bytes, 0xC)
        format = Int(bytes[0x10])
        guard format <= 16 else { return nil }
        var planes: [Plane] = []
        for index in 0..<planeCount {
            let base = 0x12 + 10 * index
            func half(_ offset: Int) -> Int { Int(bytes.loadUnaligned(fromByteOffset: base + offset, as: UInt16.self)) }
            let plane = Plane(
                width: half(0), height: half(2), sliceWidth: half(4), sliceHeight: half(6),
                bits: Int(bytes[base + 8]), components: Int(bytes[base + 9]))
            guard plane.width != 0, plane.width > (plane.sliceWidth - 1) & 0xFFFF,
                  plane.height != 0, plane.height > (plane.sliceHeight - 1) & 0xFFFF,
                  plane.sliceWidth > 63 || plane.width == plane.sliceWidth,
                  plane.sliceHeight > 63 || plane.height == plane.sliceHeight,
                  (8...16).contains(plane.bits),
                  plane.components == YZipPixelFormat.components(format, plane: index) else { return nil }
            planes.append(plane)
        }
        self.planes = planes
    }

    init(image: YZipImage) {
        totalSize = 0
        headerSize = Self.size(planes: image.planes.count)
        tableSize = 0
        magic = magicSingle
        identifier = image.identifier
        format = image.format
        planes = image.planes.enumerated().map { index, plane in
            Plane(width: plane.width, height: plane.height, sliceWidth: plane.width, sliceHeight: plane.height,
                  bits: plane.bits, components: YZipPixelFormat.components(image.format, plane: index))
        }
    }

    func write(into buffer: UnsafeMutableRawPointer) {
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: headerSize)
        buffer.storeBytes(of: UInt32(truncatingIfNeeded: totalSize).littleEndian, toByteOffset: 0, as: UInt32.self)
        buffer.storeBytes(of: UInt16(truncatingIfNeeded: headerSize).littleEndian, toByteOffset: 4, as: UInt16.self)
        buffer.storeBytes(of: UInt16(truncatingIfNeeded: tableSize).littleEndian, toByteOffset: 6, as: UInt16.self)
        buffer.storeBytes(of: magic.littleEndian, toByteOffset: 8, as: UInt32.self)
        buffer.storeBytes(of: identifier.littleEndian, toByteOffset: 0xC, as: UInt32.self)
        buffer.storeBytes(of: UInt8(format), toByteOffset: 0x10, as: UInt8.self)
        buffer.storeBytes(of: UInt8(planes.count), toByteOffset: 0x11, as: UInt8.self)
        for (index, plane) in planes.enumerated() {
            let base = 0x12 + 10 * index
            for (offset, value) in [(0, plane.width), (2, plane.height), (4, plane.sliceWidth), (6, plane.sliceHeight)] {
                buffer.storeBytes(of: UInt16(truncatingIfNeeded: value).littleEndian, toByteOffset: base + offset, as: UInt16.self)
            }
            buffer.storeBytes(of: UInt8(plane.bits), toByteOffset: base + 8, as: UInt8.self)
            buffer.storeBytes(of: UInt8(plane.components), toByteOffset: base + 9, as: UInt8.self)
        }
    }

    /// Chooses slice sizes, switching to tiled (`YZPM`) mode for large images.
    mutating func chooseSlices(format: Int) {
        var tileWidth = planes[0].width
        var tileHeight = planes[0].height
        func samples(_ width: Int, _ height: Int) -> Int {
            planes.indices.reduce(0) { total, plane in
                total + (width >> YZipPixelFormat.widthShift(format, plane: plane))
                    * (height >> YZipPixelFormat.heightShift(format, plane: plane)) * planes[plane].components
            }
        }
        while samples(tileWidth, tileHeight) >= tiledThreshold {
            if tileWidth > tileHeight { tileWidth = (tileWidth + 1) >> 1 } else { tileHeight = (tileHeight + 1) >> 1 }
            magic = magicTiled
        }
        for index in planes.indices {
            var width = planes[index].width
            var height = planes[index].height
            if magic == magicTiled {
                guard index == 0 else { continue }
                width = tileWidth
                height = tileHeight
            } else {
                var divisor = 3
                var product = 1
                repeat {
                    if width > height { width = (width + divisor - 1) / divisor } else { height = (height + divisor - 1) / divisor }
                    product *= divisor
                    divisor = 2
                } while product < 24
            }
            var sliceWidth = (width + 7) & ~7
            var sliceHeight = (height + 7) & ~7
            if (width + 7) & 0xFFFF <= 63 { sliceWidth = 64 }
            if (height + 7) & 0xFFFF <= 63 { sliceHeight = 64 }
            planes[index].sliceWidth = min(sliceWidth, planes[index].width)
            planes[index].sliceHeight = min(sliceHeight, planes[index].height)
        }
    }
}

// MARK: - Slices

/// One slice of one plane: its rectangle and how its rows map to internal rows.
private struct YZipSlice {
    let plane: Int
    let x: Int, y: Int, width: Int, height: Int
    let bits: Int
    let components: Int
    let format: Int

    var convertAtOnce: Int { YZipPixelFormat.convertAtOnce(format) }
    var rowsPerChunk: Int { convertAtOnce / YZipPixelFormat.processAtOnce(format) }
    var chunks: Int { (height + convertAtOnce - 1) / convertAtOnce }
    var internalRows: Int { chunks * rowsPerChunk }
    var internalWidth: Int { width * components * YZipPixelFormat.processAtOnce(format) }

    static func all(header: YZipHeader) -> [YZipSlice] {
        var slices: [YZipSlice] = []
        for (index, plane) in header.planes.enumerated() {
            for y in stride(from: 0, to: plane.height, by: plane.sliceHeight) {
                for x in stride(from: 0, to: plane.width, by: plane.sliceWidth) {
                    slices.append(YZipSlice(
                        plane: index, x: x, y: y,
                        width: min(x + plane.sliceWidth, plane.width) - x,
                        height: min(y + plane.sliceHeight, plane.height) - y,
                        bits: plane.bits, components: plane.components, format: header.format))
                }
            }
        }
        return slices
    }

    /// Converts the slice's pixels into internal rows.
    func convertedRows(of image: YZipImage, conversion: YZipRowConversion) -> [UInt16] {
        let plane = image.planes[self.plane]
        let stride = internalWidth
        var rows = [UInt16](repeating: 0, count: max(internalRows * stride, 1))
        guard let base = plane.data else { return rows }
        let bytesPerPixel = YZipPixelFormat.bytesPerPixel(format, bits: bits, plane: self.plane)
        let msbShift = YZipPixelFormat.isMSBLayout(format) ? 16 - bits : 0
        rows.withUnsafeMutableBufferPointer { buffer in
            for chunk in 0..<chunks {
                let sourceRow = y + chunk * convertAtOnce
                let target = buffer.baseAddress! + chunk * rowsPerChunk * stride
                conversion.toInternal(
                    target, internalStride: stride,
                    source: UnsafeRawPointer(base + bytesPerPixel * x + plane.bytesPerRow * sourceRow),
                    sourceStride: plane.bytesPerRow, rowsAvailable: plane.height - sourceRow, width: width)
                if msbShift > 0 {
                    for i in 0..<(rowsPerChunk * stride) { target[i] >>= UInt16(msbShift) }
                }
            }
        }
        return rows
    }

    /// Writes decoded internal rows back to the image.
    func store(_ rows: inout [UInt16], into image: YZipImage, conversion: YZipRowConversion) {
        let plane = image.planes[self.plane]
        guard let base = plane.data else { return }
        let stride = internalWidth
        let bytesPerPixel = YZipPixelFormat.bytesPerPixel(format, bits: bits, plane: self.plane)
        let msbShift = YZipPixelFormat.isMSBLayout(format) ? 16 - bits : 0
        rows.withUnsafeMutableBufferPointer { buffer in
            if msbShift > 0 {
                for i in buffer.indices { buffer[i] <<= UInt16(msbShift) }
            }
            for chunk in 0..<chunks {
                let destinationRow = y + chunk * convertAtOnce
                conversion.fromInternal(
                    UnsafePointer(buffer.baseAddress! + chunk * rowsPerChunk * stride), internalStride: stride,
                    destination: base + bytesPerPixel * x + plane.bytesPerRow * destinationRow,
                    destinationStride: plane.bytesPerRow, rowsAvailable: plane.height - destinationRow, width: width)
            }
        }
    }
}

// MARK: - Encoding

private func encodeImage(_ image: YZipImage, into destination: UnsafeMutableRawPointer, capacity: Int) -> Int {
    guard image.isEncodable else { return 0 }
    var header = YZipHeader(image: image)
    guard header.headerSize <= capacity else { return 0 }
    header.chooseSlices(format: image.format)
    header.totalSize = header.headerSize & 0xFFFE
    if header.magic == magicTiled {
        header.write(into: destination)
        let tile = header.planes[0]
        var total = header.totalSize
        var y = 0
        while y < tile.height {
            var x = 0
            while x < tile.width {
                guard let sub = image.rectangle(
                    x: x, y: y, width: min(x + tile.sliceWidth, tile.width) - x,
                    height: min(y + tile.sliceHeight, tile.height) - y) else { return 0 }
                let written = encodeImage(sub, into: destination + total, capacity: capacity - total)
                guard written > 0 else { return 0 }
                total += written
                x += tile.sliceWidth
            }
            y += tile.sliceHeight
        }
        destination.storeBytes(of: UInt32(truncatingIfNeeded: total).littleEndian, as: UInt32.self)
        return Int(UInt32(truncatingIfNeeded: total))
    }
    let bodyStart = header.totalSize
    guard let body = encodeBody(image: image, header: &header, capacity: capacity - bodyStart) else { return 0 }
    header.totalSize = bodyStart + body.count
    header.write(into: destination)
    body.withUnsafeBytes { (destination + bodyStart).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    return Int(UInt32(truncatingIfNeeded: header.totalSize))
}

/// Tables then slices, as `yzip_jobs_encode`. Returns nil on overflow.
private func encodeBody(image: YZipImage, header: inout YZipHeader, capacity: Int) -> [UInt8]? {
    let slices = YZipSlice.all(header: header)
    var statistics = header.planes.map { _ in
        [YZipPlaneCoder.Statistics](repeating: .init(), count: YZipPlaneCoder.contextCount)
    }
    var analyzed: [YZipPlaneCoder.EncodedSlice] = []
    for slice in slices {
        guard let conversion = YZipRowConversion(format: slice.format, bits: slice.bits, components: slice.components)
        else { return nil }
        let rows = slice.convertedRows(of: image, conversion: conversion)
        let capacity = ((slice.bits + 2) * slice.width * slice.height * slice.components + 0x400) >> 3
        let result = rows.withUnsafeBufferPointer { buffer in
            YZipPlaneCoder.analyze(
                rows: buffer.baseAddress!, stride: slice.internalWidth, width: slice.internalWidth,
                rowCount: slice.internalRows, sliceWidth: slice.width, sliceHeight: slice.height,
                bits: slice.bits, capacity: capacity, statistics: &statistics[slice.plane])
        }
        guard let result else { return nil }
        analyzed.append(result)
    }

    // Tables, with the platform's per-plane free-space check.
    let usable = max(capacity & ~3, 0)
    var buffer = [UInt8](repeating: 0, count: usable + 16)
    var writer = YZipWordWriter(cursor: 0, step: 4)
    var tables: [[YZipPlaneCoder.Entry]] = []
    for (index, plane) in header.planes.enumerated() {
        let free = (usable - 7) - writer.cursor - writer.pendingWordBytes
        guard free >= (plane.bits * 0x29A + 0x256C) >> 3 else { return nil }
        let used = statistics[index].map { $0.count != 0 }
        let table = statistics[index].map { stat in
            stat.count != 0 ? YZipPlaneCoder.fitEntry(stat, bits: plane.bits) : YZipPlaneCoder.Entry()
        }
        YZipPlaneCoder.writeTable(table, used: used, bits: plane.bits, into: &writer, buffer: &buffer)
        tables.append(table)
    }
    store64(writer.accumulator, at: writer.cursor, in: &buffer)
    let tableSize = (writer.cursor + (writer.pending + 7) / 8 + 3) & 0xFFFC
    header.tableSize = tableSize

    var output = Array(buffer[0..<tableSize])
    for (slice, encoded) in zip(slices, analyzed) {
        guard let bytes = YZipPlaneCoder.emit(encoded, table: tables[slice.plane], bits: slice.bits),
              output.count + bytes.count + 4 <= capacity else { return nil }
        withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { output.append(contentsOf: $0) }
        output.append(contentsOf: bytes)
    }
    return output
}

// MARK: - Decoding

private func decodeImage(_ image: YZipImage, payload: UnsafeRawBufferPointer) -> Int {
    guard let header = YZipHeader(payload),
          image.planes.count == header.planes.count, image.format == header.format else { return 0 }
    for (plane, entry) in zip(image.planes, header.planes) {
        guard plane.data != nil, plane.width == entry.width, plane.height == entry.height,
              image.requestedBits == UInt32(entry.bits) else { return 0 }
    }
    image.identifier = header.identifier
    var cursor = header.headerSize
    if header.magic == magicTiled {
        let tile = header.planes[0]
        guard header.tableSize == 0, tile.height != 0 else { return 0 }
        var total = 0
        var y = 0
        while y < tile.height {
            var x = 0
            while x < tile.width {
                guard let sub = image.rectangle(
                    x: x, y: y, width: min(x + tile.sliceWidth, tile.width) - x,
                    height: min(y + tile.sliceHeight, tile.height) - y),
                    cursor < payload.count else { return 0 }
                let rest = UnsafeRawBufferPointer(rebasing: payload[cursor...])
                let decoded = decodeImage(sub, payload: rest)
                guard decoded > 0 else { return 0 }
                total += decoded
                cursor += Int(load32(rest, 0))
                x += tile.sliceWidth
            }
            y += tile.sliceHeight
        }
        return total
    }
    let body = UnsafeRawBufferPointer(rebasing: payload[cursor...])
    guard body.count >= header.tableSize else { return 0 }
    var reader = YZipWordReader(body, from: 0, to: header.tableSize & ~3, forward: true)
    let tables = header.planes.map { YZipPlaneCoder.readTable(bits: $0.bits, from: &reader) }
    var position = header.tableSize
    var total = 0
    for slice in YZipSlice.all(header: header) {
        guard position + 4 <= body.count else { return 0 }
        let size = Int(load32(body, position))
        guard position + size + 4 <= body.count,
              let conversion = YZipRowConversion(format: slice.format, bits: slice.bits, components: slice.components)
        else { return 0 }
        var rows = [UInt16](repeating: 0, count: max(slice.internalRows * slice.internalWidth, 1))
        let decoded = rows.withUnsafeMutableBufferPointer { buffer in
            YZipPlaneCoder.decode(
                body, start: position + 4, size: size, sliceWidth: slice.width, sliceHeight: slice.height,
                bits: slice.bits, table: tables[slice.plane], rows: buffer.baseAddress!,
                stride: slice.internalWidth, width: slice.internalWidth, rowCount: slice.internalRows)
        }
        guard decoded else { return 0 }
        slice.store(&rows, into: image, conversion: conversion)
        total += slice.width * slice.components * slice.height << (slice.bits > 8 ? 1 : 0)
        position += size + 4
    }
    return total
}

// MARK: - Exported API

/// Creates an image of `width` x `height` with `bitsPerComponent` bits in
/// `format` (0-16), or nil for an unsupported combination.
public func yzip_image_create(_ width: UInt32, _ height: UInt32, _ bitsPerComponent: UInt32, _ format: UInt32) -> YZipImage? {
    YZipImage(
        width: Int(width), height: Int(height), bits: Int(bitsPerComponent & 0xFF), format: Int(format),
        requestedBits: bitsPerComponent)
}

/// Creates an image matching the geometry recorded in a payload header.
public func yzip_image_create_with_payload(_ payload: UnsafeRawPointer, _ size: Int) -> YZipImage? {
    guard let header = YZipHeader(UnsafeRawBufferPointer(start: payload, count: size)) else { return nil }
    let plane = header.planes[0]
    return YZipImage(width: plane.width, height: plane.height, bits: plane.bits, format: header.format)
}

/// Releases an image; buffers bound to it remain owned by the caller.
public func yzip_image_destroy(_ image: YZipImage?) {}

/// Encodes the image into `destination`. Returns the payload size, or 0 when
/// the image is incomplete or the capacity is insufficient.
public func yzip_image_encode(
    _ image: YZipImage?, _ codec: YZipCodec?, _ destination: UnsafeMutableRawPointer, _ capacity: Int
) -> Int {
    guard let image else { return 0 }
    return encodeImage(image, into: destination, capacity: capacity)
}

/// Decodes a payload into the image's bound planes. Returns the number of
/// sample bytes written, or 0 on a mismatched or corrupt payload.
public func yzip_image_decode(
    _ image: YZipImage?, _ codec: YZipCodec?, _ payload: UnsafeRawPointer, _ size: Int
) -> Int {
    guard let image else { return 0 }
    return decodeImage(image, payload: UnsafeRawBufferPointer(start: payload, count: size))
}

/// Writes the 32-byte image descriptor: u64 total plane bytes, u32 width,
/// height, bits per component (all 32 bits as requested), plane count,
/// format and identifier.
@discardableResult
public func yzip_image_get_descriptor(_ image: YZipImage?, _ descriptor: UnsafeMutableRawPointer) -> Int32 {
    descriptor.initializeMemory(as: UInt8.self, repeating: 0, count: 32)
    guard let image, !image.planes.isEmpty else { return -1 }
    descriptor.storeBytes(of: UInt64(image.totalBytes), toByteOffset: 0, as: UInt64.self)
    let fields = [image.planes[0].width, image.planes[0].height, Int(image.requestedBits), image.planes.count, image.format]
    for (index, value) in fields.enumerated() {
        descriptor.storeBytes(of: UInt32(truncatingIfNeeded: value), toByteOffset: 8 + 4 * index, as: UInt32.self)
    }
    descriptor.storeBytes(of: image.identifier, toByteOffset: 0x1C, as: UInt32.self)
    return 0
}

/// Writes the 32-byte plane descriptor: data pointer, u64 plane bytes, u64
/// bytes per row, u32 width and height.
@discardableResult
public func yzip_image_get_plane_descriptor(
    _ image: YZipImage?, _ plane: UInt32, _ descriptor: UnsafeMutableRawPointer
) -> Int32 {
    descriptor.initializeMemory(as: UInt8.self, repeating: 0, count: 32)
    guard let image, Int(plane) < image.planes.count else { return -1 }
    let entry = image.planes[Int(plane)]
    descriptor.storeBytes(of: UInt(bitPattern: entry.data), toByteOffset: 0, as: UInt.self)
    descriptor.storeBytes(of: UInt64(entry.bytesPerRow * entry.height), toByteOffset: 8, as: UInt64.self)
    descriptor.storeBytes(of: UInt64(entry.bytesPerRow), toByteOffset: 0x10, as: UInt64.self)
    descriptor.storeBytes(of: UInt32(entry.width), toByteOffset: 0x18, as: UInt32.self)
    descriptor.storeBytes(of: UInt32(entry.height), toByteOffset: 0x1C, as: UInt32.self)
    return 0
}

/// Upper bound of an encoded payload: header, worst-case tables and
/// (bits + 2) bits per sample plus slack per plane. Like the platform it
/// uses the full requested depth in 32-bit arithmetic (the table bound and
/// `bits + 2` wrap; the sample product widens to 64 bits).
public func yzip_image_get_max_payload_size(_ image: YZipImage?) -> Int {
    guard let image else { return 0 }
    let bits = image.requestedBits
    var size = YZipHeader.size(planes: image.planes.count)
    for (index, plane) in image.planes.enumerated() {
        size += Int((bits &* 0x29A &+ 0x256C) >> 3)
        let samples = UInt32(truncatingIfNeeded: plane.width * plane.height)
            &* UInt32(YZipPixelFormat.components(image.format, plane: index))
        size += Int((UInt64(samples) * UInt64(bits &+ 2) + 0x400) >> 3)
    }
    return size
}

/// Binds one contiguous buffer holding every plane in order. Returns 0, or
/// -1 (unbinding all planes) when the buffer is too small.
public func yzip_image_set_data(_ image: YZipImage?, _ data: UnsafeMutableRawPointer?, _ size: Int) -> Int32 {
    guard let image, let data, size != 0 else { return -1 }
    var offset = 0
    for index in image.planes.indices {
        image.planes[index].data = data + offset
        offset += image.planes[index].bytesPerRow * image.planes[index].height
    }
    guard offset <= size else {
        for index in image.planes.indices { image.planes[index].data = nil }
        return -1
    }
    return 0
}

/// Binds one plane's buffer; `bytesPerRow` 0 selects the packed row size.
public func yzip_image_set_plane_data(
    _ image: YZipImage?, _ plane: UInt32, _ data: UnsafeMutableRawPointer?, _ size: Int, _ bytesPerRow: Int
) -> Int32 {
    guard let image, let data, size != 0, Int(plane) < image.planes.count else { return -1 }
    let entry = image.planes[Int(plane)]
    guard entry.width >> 16 == 0, entry.height >> 16 == 0 else { return -1 }
    let packed = entry.width * YZipPixelFormat.bytesPerPixel(image.format, bits: entry.bits, plane: Int(plane))
    let rowBytes = bytesPerRow == 0 ? packed : bytesPerRow
    guard rowBytes >= packed, size >= rowBytes * entry.height else { return -1 }
    image.planes[Int(plane)].data = data
    image.planes[Int(plane)].bytesPerRow = rowBytes
    return 0
}

/// Sets the identifier recorded in encoded payload headers.
public func yzip_image_set_identifier(_ image: YZipImage?, _ identifier: UInt32) {
    image?.identifier = identifier
}

/// Creates a codec; flags 1 requests serial processing.
public func yzip_codec_create(_ flags: UInt32) -> YZipCodec? {
    YZipCodec(flags: flags)
}

/// Releases a codec.
public func yzip_codec_destroy(_ codec: YZipCodec?) {}
