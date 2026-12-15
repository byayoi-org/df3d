#pragma once
#include "stream.hpp"
#ifndef _WIN32
#include <poll.h>
#endif
namespace transport {
using namespace wire;
struct Message {
    Header head;
    Bytes data;
};
inline std::vector<Message> pending;
inline Request areas;
inline Clock::time_point received;
inline bool active(const Area &a) {
    return a.ttlMs && Clock::now() - received < std::chrono::milliseconds(a.ttlMs);
}
inline uint64_t epoch = uint64_t(Clock::now().time_since_epoch().count()), sequence = 0;
inline End end;
inline void write(const Header &h, const void *data) {
    if (fwrite(&h, 1, sizeof h, stdout) != sizeof h || (h.bytes && fwrite(data, 1, h.bytes, stdout) != h.bytes))
        std::exit(0);
}
inline void flush() {
    end.records = uint32_t(pending.size());
    for (auto &m : pending)
        write(m.head, m.data.data());
    write({Magic, '!', Replace, epoch, sequence, sequence, sizeof end}, &end);
    if (fflush(stdout))
        std::exit(0);
    pending.clear();
}
inline void enqueue(char tag, const Bytes &b, Mode mode = Patch, uint64_t rev = 0) {
    pending.push_back(
        {{Magic, tag, mode, epoch, sequence, rev ? rev : sequence, uint32_t(b.size())}, b});
}
inline void requests() {
    static Request request;
    constexpr size_t bytes = sizeof request;
    static size_t pos = 0;
    for (;;) {
#ifdef _WIN32
        DWORD ready = 0, count = 0;
        auto pipe = GetStdHandle(STD_INPUT_HANDLE);
        if (!PeekNamedPipe(pipe, nullptr, 0, nullptr, &ready, nullptr) || !ready)
            break;
        if (!ReadFile(pipe, reinterpret_cast<char *>(&request) + pos, DWORD(bytes - pos), &count, nullptr) ||
            !count)
            break;
#else
        pollfd pipe{STDIN_FILENO, POLLIN, 0};
        if (poll(&pipe, 1, 0) < 1 || !(pipe.revents & POLLIN))
            break;
        auto count = read(STDIN_FILENO, reinterpret_cast<char *>(&request) + pos, bytes - pos);
        if (count <= 0)
            break;
#endif
        pos += count;
        if (pos == bytes) {
            pos = 0;
            if (request.magic != Magic || request.epoch != epoch)
                continue;
            if (request.generation > areas.generation && request.count > 0 && request.count <= 4) {
                received = Clock::now();
                areas = request;
            }
        }
    }
}
inline void begin(bool reset, uint32_t tick) {
    if (reset) {
        ++epoch;
        sequence = 0;
        areas = {};
    }
    pending.clear();
    ++sequence;
    end = {};
    end.firstTick = tick;
    requests();
}
} // namespace transport
inline void send(char tag, const Bytes &b) {
    using namespace transport;
    if (tag == 'S') {
        begin(false, 0);
        enqueue(tag, b, Unavailable);
        flush();
        return;
    }
    auto full = std::string_view("RJEUBWFZ").find(tag) != std::string_view::npos;
    enqueue(tag, b, full ? (b.empty() ? Erase : Replace) : Patch);
}
