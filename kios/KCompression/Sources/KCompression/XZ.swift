import Foundation

/// CRC-32 (reflected, polynomial 0xEDB88320) as used by the xz container format.
enum XZCRC32 {
    static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) != 0 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
            }
            table[index] = value
        }
        return table
    }()

    static func checksum(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        var value: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            value = table[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8)
        }
        return value ^ 0xFFFF_FFFF
    }
}

/// Writes xz variable-length integers.
struct XZVarintWriter {
    private(set) var bytes: [UInt8] = []

    mutating func write(_ value: UInt64) {
        var remaining = value
        while true {
            var byte = UInt8(remaining & 0x7F)
            remaining >>= 7
            if remaining != 0 { byte |= 0x80 }
            bytes.append(byte)
            if remaining == 0 { return }
        }
    }
}

/// xz container and LZMA2 chunk encoder/decoder.
enum XZCodec {
    private static let streamHeaderMagic: [UInt8] = [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]
    /// LZMA2 dictionary-size property byte: dictionary size 8 MiB.
    private static let lzma2Properties: UInt8 = 22

    /// Encodes `input` as an xz stream with no check and a single block (both
    /// sizes in its header) holding the LZMA2 data of `LZMA2Encoder`,
    /// byte-identical to the platform's LZMA (0x306).
    static func encode(_ input: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(input.count + input.count / 65_536 * 8 + 128)
        output.append(contentsOf: streamHeaderMagic)
        output.append(contentsOf: [0x00, 0x00])
        let flagsBytes: [UInt8] = [0x00, 0x00]
        flagsBytes.withUnsafeBufferPointer { flags in
            appendCRC32(of: flags, to: &output)
        }

        // The block header's size is fixed before encoding from the worst-case
        // compressed size (input + 3 per started 64 KiB + 1); a payload over
        // that bound is replaced by stored 64 KiB chunks with dictionary
        // property 0. Empty input has no block.
        var indexBytes: [UInt8] = [0x00, input.isEmpty ? 0x00 : 0x01]
        if !input.isEmpty {
            let bound = input.count + (input.count + 65_535) / 65_536 * 3 + 1
            var payload = LZMA2Encoder.encode(input)
            var properties = lzma2Properties
            if payload.count > bound {
                payload = []
                properties = 0
                var position = 0
                while position < input.count {
                    let size = min(65_536, input.count - position)
                    payload.append(position == 0 ? 0x01 : 0x02)
                    payload.append(UInt8((size - 1) >> 8))
                    payload.append(UInt8((size - 1) & 0xff))
                    payload += input[position..<(position + size)]
                    position += size
                }
                payload.append(0x00)
            }
            func varint(_ value: Int) -> [UInt8] {
                var writer = XZVarintWriter()
                writer.write(UInt64(value))
                return writer.bytes
            }
            let headerSize = (1 + 1 + varint(bound).count + varint(input.count).count + 3 + 4 + 3) & ~3
            var headerBytes: [UInt8] = [UInt8(headerSize / 4 - 1), 0xC0]
            headerBytes += varint(payload.count)
            headerBytes += varint(input.count)
            headerBytes += [0x21, 0x01, properties]
            headerBytes += [UInt8](repeating: 0, count: headerSize - 4 - headerBytes.count)
            headerBytes.withUnsafeBufferPointer { header in
                appendCRC32(of: header, to: &headerBytes)
            }
            output += headerBytes
            output += payload
            while output.count % 4 != 0 { output.append(0) }
            // Index record: unpadded size (header + data, no check field) and size.
            indexBytes += varint(headerBytes.count + payload.count)
            indexBytes += varint(input.count)
        }
        while indexBytes.count % 4 != 0 { indexBytes.append(0) }
        indexBytes.withUnsafeBufferPointer { index in
            appendCRC32(of: index, to: &indexBytes)
        }
        let indexSize = indexBytes.count
        output.append(contentsOf: indexBytes)

        // Footer: CRC32 of backward size + stream flags, backward size, flags, "YZ".
        var footerBody: [UInt8] = []
        let backwardSize = UInt32(indexSize / 4 - 1)
        footerBody.append(UInt8(backwardSize & 0xFF))
        footerBody.append(UInt8((backwardSize >> 8) & 0xFF))
        footerBody.append(UInt8((backwardSize >> 16) & 0xFF))
        footerBody.append(UInt8((backwardSize >> 24) & 0xFF))
        footerBody.append(contentsOf: [0x00, 0x00])
        footerBody.withUnsafeBufferPointer { body in
            appendCRC32(of: body, to: &output)
        }
        output.append(contentsOf: footerBody)
        output.append(contentsOf: [0x59, 0x5A])
        return output
    }

    private static func appendCRC32(of bytes: UnsafeBufferPointer<UInt8>, to output: inout [UInt8]) {
        let crc = XZCRC32.checksum(bytes)
        output.append(UInt8(crc & 0xFF))
        output.append(UInt8((crc >> 8) & 0xFF))
        output.append(UInt8((crc >> 16) & 0xFF))
        output.append(UInt8((crc >> 24) & 0xFF))
    }
}
