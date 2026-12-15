#pragma once

#include <algorithm>
#include <array>
#include <cstdint>
#include <span>
#include <stdexcept>
#include <string>

namespace voxel {
using Bytes = std::span<const uint8_t>;
using Brick = std::array<uint16_t, 512>;

inline void require(bool valid, const std::string &message) {
    if (!valid) throw std::runtime_error(message);
}

class Planes {
    Bytes bytes;
    size_t cursor = 0;
public:
    explicit Planes(Bytes source) : bytes(source) {}
    unsigned bit() {
        if (cursor >= bytes.size() * 8) throw std::runtime_error("incomplete control stream");
        const size_t offset = cursor++;
        return (bytes[offset / 8] >> (offset % 8)) & 1;
    }
    unsigned run(unsigned available) {
        unsigned length = 1;
        while (bit()) {
            length = length * 2 + bit();
            if (length > available) throw std::runtime_error("run exceeds plane");
        }
        return length;
    }
    uint8_t literal() {
        if (bytes.size() <= (cursor + 7) / 8) throw std::runtime_error("missing literal");
        const uint8_t value = bytes.back();
        bytes = bytes.first(bytes.size() - 1);
        return value;
    }
    void finish() const {
        if ((cursor + 7) / 8 != bytes.size()) throw std::runtime_error("unused control bytes");
    }
};

inline Brick unpack(Bytes payload) {
    Planes source(payload);
    Brick samples;
    uint8_t recent = 0, older = 0, special = 0;
    for (unsigned start = 0; start < samples.size();) {
        const uint8_t material = source.bit() ? source.literal() : older;
        const unsigned count = source.run(samples.size() - start);
        std::fill_n(samples.begin() + start, count, material);
        older = recent;
        recent = material;
        start += count;
    }
    for (unsigned start = 0; start < samples.size();) {
        const unsigned category = samples[start];
        const bool stored = source.bit();
        const uint8_t value = stored ? source.literal() : category >= 128 ? special : category ? 255 : 0;
        if (stored && category >= 128) special = value;
        const bool single = stored && category < 128 && value != 0 && value != 255;
        const unsigned end = start + (single ? 1 : source.run(samples.size() - start));
        while (start < end) samples[start++] |= uint16_t(value) << 8;
    }
    source.finish();
    return samples;
}

struct Counts {
    uint64_t columns = 0, uniform = 0, compressed = 0;
};

template<class Visitor>
void column(Bytes data, Counts &stats, Visitor emit) {
    require(data.size() >= 4, "missing column header");
    const unsigned height = data[0] + 256 * data[1];
    const unsigned length = data[2] + 256 * data[3];
    require(length + 4 <= data.size(), "truncated column header");
    Planes control(data.subspan(4, length));
    auto body = data.subspan(4 + length);
    auto take = [&](unsigned count) {
        if (count > body.size()) throw std::runtime_error("truncated column body");
        auto part = body.first(count);
        body = body.subspan(count);
        return part;
    };
    uint16_t uniform = 0;
    for (unsigned base = 0; base < height;) {
        const unsigned count = control.run(height - base);
        if (control.bit()) {
            stats.compressed += count;
            for (unsigned index = 0; index < count; ++index) {
                unsigned size = 0;
                for (int shift = 0; shift < 10; ++shift) size |= control.bit() << shift;
                const Brick samples = unpack(take(size));
                emit(base + index, 1u, 0, &samples);
            }
        } else {
            if (control.bit()) {
                const bool stored = control.bit();
                const uint8_t material = take(1)[0];
                const uint8_t density = stored ? take(1)[0] : material ? 255 : 0;
                uniform = material | (uint16_t(density) << 8);
            }
            stats.uniform += count;
            emit(base, count, uniform, nullptr);
        }
        base += count;
    }
    control.finish();
    require(body.empty(), "unused column body");
    ++stats.columns;
}

template<class Visitor>
void tile(Bytes data, Counts &stats, Visitor emit) {
    require(data.size() >= 2, "missing tile dimensions");
    const unsigned width = data[0], depth = data[1], count = width * depth;
    const unsigned header = 2 + count * 3;
    require(count && header <= data.size(), "invalid column directory");
    auto offset = [&](unsigned index) -> size_t {
        if (index == count) return data.size();
        const unsigned pos = 2 + index * 3;
        return header + data[pos] + 256 * data[pos + 1] + 65536 * data[pos + 2];
    };
    require(offset(0) == header, "invalid first column offset");
    for (unsigned index = 0; index < count; ++index) {
        const size_t begin = offset(index), end = offset(index + 1);
        require(begin <= end && end <= data.size(), "column outside tile");
        try {
            column(data.subspan(begin, end - begin), stats,
                [&](unsigned base, unsigned length, uint16_t value, const Brick *brick) {
                    emit(index % width, base, index / width, length, value, brick);
                });
        } catch (const std::exception &error) {
            throw std::runtime_error("column " + std::to_string(index) + ": " + error.what());
        }
    }
}
}
