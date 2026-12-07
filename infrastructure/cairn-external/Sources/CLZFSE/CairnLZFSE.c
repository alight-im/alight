#include "CairnLZFSE.h"
#include "lzfse.h"
#include "lzfse_internal.h"

size_t cairn_lzfse_encode(uint8_t *output, size_t output_size,
                         const uint8_t *input, size_t input_size) {
    return lzfse_encode_buffer(output, output_size, input, input_size, NULL);
}

cairn_lzfse_status cairn_lzfse_decode(uint8_t *output, size_t output_size,
                                     const uint8_t *input, size_t input_size,
                                     size_t *written) {
    lzfse_decoder_state *state = calloc(1, sizeof(*state));
    if (state == NULL) {
        return cairn_lzfse_unavailable;
    }
    state->src = state->src_begin = input;
    state->src_end = input + input_size;
    state->dst = state->dst_begin = output;
    state->dst_end = output + output_size;

    cairn_lzfse_status result;
    switch (lzfse_decode(state)) {
    case LZFSE_STATUS_OK:
        *written = (size_t)(state->dst - output);
        result = state->src == state->src_end ? cairn_lzfse_decoded : cairn_lzfse_trailing;
        break;
    case LZFSE_STATUS_DST_FULL:
        result = cairn_lzfse_needs_output;
        break;
    case LZFSE_STATUS_SRC_EMPTY:
        result = cairn_lzfse_truncated;
        break;
    default:
        result = cairn_lzfse_invalid;
        break;
    }
    free(state);
    return result;
}

struct cairn_lzfse_stream {
    lzfse_decoder_state state;
    uint8_t *output;
};

cairn_lzfse_stream *cairn_lzfse_stream_create(const uint8_t *input, size_t input_size,
                                              uint8_t *output) {
    cairn_lzfse_stream *stream = calloc(1, sizeof(*stream));
    if (stream == NULL) {
        return NULL;
    }
    stream->output = output;
    stream->state.src = stream->state.src_begin = input;
    stream->state.src_end = input + input_size;
    stream->state.dst = stream->state.dst_begin = output;
    stream->state.dst_end = output;
    return stream;
}

cairn_lzfse_status cairn_lzfse_stream_decode(cairn_lzfse_stream *stream, size_t output_limit,
                                             size_t *written, size_t *consumed) {
    lzfse_decoder_state *state = &stream->state;
    state->dst_end = stream->output + output_limit;
    int status = lzfse_decode(state);
    *written = (size_t)(state->dst - stream->output);
    *consumed = (size_t)(state->src - state->src_begin);
    switch (status) {
    case LZFSE_STATUS_OK:
        return state->src == state->src_end ? cairn_lzfse_decoded : cairn_lzfse_trailing;
    case LZFSE_STATUS_DST_FULL:
        return cairn_lzfse_needs_output;
    case LZFSE_STATUS_SRC_EMPTY:
        return cairn_lzfse_truncated;
    default:
        return cairn_lzfse_invalid;
    }
}

void cairn_lzfse_stream_destroy(cairn_lzfse_stream *stream) {
    free(stream);
}
