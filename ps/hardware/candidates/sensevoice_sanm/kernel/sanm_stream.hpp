#pragma once

#ifdef __SYNTHESIS__
#include <hls_stream.h>
#else
#include <deque>
namespace hls {
template <class T> class stream {
    std::deque<T> values;
public:
    void write(T value) { values.push_back(value); }
    T read() {
        const T result = values.front();
        values.pop_front();
        return result;
    }
};
}
#endif
