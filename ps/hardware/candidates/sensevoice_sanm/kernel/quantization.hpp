#pragma once

inline int round_even(float value) {
    const bool negative = value < 0;
    const float magnitude = negative ? -value : value;
    const int whole = int(magnitude);
    const float fraction = magnitude - float(whole);
    const int rounded = whole + int(fraction > 0.5f || (fraction == 0.5f && (whole & 1)));
    return negative ? -rounded : rounded;
}

inline unsigned unsigned_code(float quotient, unsigned zero) {
#pragma HLS INLINE
    const int code = round_even(quotient) + int(zero);
    return code < 0 ? 0 : (code > 255 ? 255 : unsigned(code));
}
