#pragma once
#include <array>
#include <bit>
#include <cstdint>
namespace wire {
static_assert(std::endian::native == std::endian::little);
constexpr uint32_t Magic = 0x44334644;
// A cell carries a 12-bit material ID and two tree layer bits.
constexpr uint16_t Cavern = 1 << 14, Excavated = 1 << 15;
enum Mode : uint8_t { Patch, Replace, Erase, Unavailable };
#pragma pack(push, 1)
struct Header {
    uint32_t magic = Magic;
    char kind{};
    Mode mode{};
    uint64_t epoch{}, sequence{}, revision{};
    uint32_t bytes{};
};
// Leases start on receipt, so the two processes need no common clock.
enum Interest : uint8_t { Footprint, Corridor, Tracked, Opening };
struct Area {
    int32_t x{}, y{}, z{};
    uint16_t radius{}, below{}, above{}, ttlMs{};
    Interest category{};
};
struct Request {
    uint32_t magic = Magic;
    uint64_t epoch{}, generation{};
    uint8_t count{};
    Area areas[4]{};
};
enum Trim : uint8_t {
    Image,
    Sewn,
    Band,
    Cover,
    Ring,
    Spike,
    Dye,
    Thread,
    Fabric,
    Illustration,
    Pages,
    Writing
};
enum ComponentSlot : uint8_t { Unassigned, BodyPanel, WorkSurface, Bedding };
struct Finish {
    int32_t item{}, author = -1;
    uint32_t generation{};
    int16_t quality = -1, wear = -1;
    uint16_t material{}, count{};
    uint8_t matched{};
};
struct Ornament {
    Trim type{};
    uint16_t material{};
    int16_t quality = -1, sub = -1;
    int32_t chunk = -1, shape = -1, dye = -1;
    uint32_t flags{};
    int32_t page = -1;
    uint16_t contents = 0;
};
enum FlowKind : int16_t { Mist = 2, MaterialDust = 3, Smoke = 5, Gas = 9, Vapor = 10 };
struct AirBlock {
    uint16_t x, y, z;
    uint32_t tick;
};
struct Flow {
    int16_t type, materialType;
    int32_t materialIndex;
    int16_t intensity, x, y, z;
    uint16_t material;
    bool operator==(const Flow &) const = default;
};
struct End {
    uint32_t records{}, firstTick{}, lastTick{}, blocks{};
    Area coverage{};
    uint64_t requestGeneration{};
};
struct Page {
    uint16_t x, y, z;
    std::array<uint16_t, 16> dirty, hidden;
};
#pragma pack(pop)
} // namespace wire
