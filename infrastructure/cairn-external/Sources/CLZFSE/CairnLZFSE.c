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
