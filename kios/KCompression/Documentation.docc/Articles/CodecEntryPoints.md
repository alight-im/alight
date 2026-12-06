# Codec entry points

`KCompressionCodec`, the package's own array-based interface for image and rendition decoders.

## Overview

`KCompressionCodec` is not a platform API. It takes and returns byte arrays and throws `CompressionCodecError`: `truncated` when input ends early, `invalid` when it is damaged, `unsupported` for unhandled algorithm values.

`decode(_:decodedCount:algorithm:)` returns at most the first `decodedCount` bytes and costs what those bytes cost: for Brotli, LZFSE, LZ4 and LZMA input past the point those bytes come from is neither read nor checked. `decode` gives the Brotli decoder a limit of `decodedCount` bytes, stopping at the first command or meta-block boundary at or after that count — a limit only `decode` sets.

`inflateZlib` requires the two zlib header bytes (method 8, no preset dictionary, the 16-bit header a multiple of 31); `inflateRaw` takes DEFLATE blocks alone. With `tolerateTruncation` both return what was decoded before input ended.

An LZ4 frame decodes block by block into one output; `bv41` matches may copy from any already-decoded byte across block boundaries, and a match reaching before the output start is `invalid`. LZFSE input is first tried with the buffer API's decoder at room `decodedCount` + 1; otherwise the block-by-block decoder decides, which checks each block's declared decoded size the buffer decoder does not.
