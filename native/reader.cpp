// Read-only Steam reader for Windows and Linux / Proton. The only output is
// the framed binary stream on the parent's stdout pipe.
#ifdef _WIN32
#define _WIN32_WINNT 0x0A00
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>
#include <io.h>
#include <psapi.h>
#include <tlhelp32.h>
#include <memory>
#else
#include <openssl/evp.h>
#include <signal.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif
#include <algorithm>
#include <array>
#include <chrono>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>
#include <string_view>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace fs = std::filesystem;
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
using Addr = uint64_t;
using Bytes = std::vector<uint8_t>;
using TileBlock = std::array<uint32_t, 256>;
using MaterialBlock = std::array<uint16_t, 256>;
struct SceneBlock {
    TileBlock cells{};
    TileBlock plants{};
    MaterialBlock materials{};
    bool operator==(const SceneBlock &) const = default;
};
using HiddenRows = std::array<uint16_t, 16>;
static_assert(sizeof(void *) == 8, "Build the reader for x86-64");

#include "df_5317.hpp"
#include "stream.hpp"

template <typename T> T at(const void *buf, size_t off) {
    T value;
    memcpy(&value, static_cast<const uint8_t *>(buf) + off, sizeof value);
    return value;
}
template <typename T> void append(Bytes &out, const T &v) {
    auto p = reinterpret_cast<const uint8_t *>(&v);
    out.insert(out.end(), p, p + sizeof v);
}
#include "transport.hpp"
void status(std::string s) {
    send('S', Bytes(s.begin(), s.end()));
}

bool matches_image(const fs::path &path) {
    std::ifstream file(path, std::ios::binary);
    std::array<char, 65536> data;
    unsigned char digest[32];
#ifdef _WIN32
    BCRYPT_HASH_HANDLE ctx;
    if (BCryptCreateHash(BCRYPT_SHA256_ALG_HANDLE, &ctx, nullptr, 0, nullptr, 0, 0) < 0)
        return false;
    bool ok = true;
    while (file && ok) {
        file.read(data.data(), data.size());
        ok = BCryptHashData(ctx, reinterpret_cast<PUCHAR>(data.data()), ULONG(file.gcount()), 0) >= 0;
    }
    ok = ok && BCryptFinishHash(ctx, digest, sizeof digest, 0) >= 0;
    BCryptDestroyHash(ctx);
    if (!ok)
        return false;
#else
    auto ctx = EVP_MD_CTX_new();
    if (!ctx)
        return false;
    EVP_DigestInit_ex(ctx, EVP_sha256(), nullptr);
    while (file) {
        file.read(data.data(), data.size());
        EVP_DigestUpdate(ctx, data.data(), file.gcount());
    }
    EVP_DigestFinal_ex(ctx, digest, nullptr);
    EVP_MD_CTX_free(ctx);
#endif
    char hex[65];
    for (int i = 0; i < 32; i++)
        snprintf(hex + 2 * i, 3, "%02x", digest[i]);
    return file.eof() && !strcmp(hex, df::sha);
}

struct Target {
    int pid = 0;
    Addr base = 0;
    fs::path path;
#ifdef _WIN32
    std::unique_ptr<void, decltype(&CloseHandle)> process{nullptr, CloseHandle};
#endif
};
#ifdef _WIN32
bool same_user(HANDLE process) {
    HANDLE token;
    if (!OpenProcessToken(process, TOKEN_QUERY, &token))
        return false;
    struct User {
        TOKEN_USER info;
        BYTE sid[SECURITY_MAX_SID_SIZE];
    } current{}, game{};
    DWORD size;
    bool ok = GetTokenInformation(token, TokenUser, &game, sizeof game, &size) &&
              GetTokenInformation(GetCurrentProcessToken(), TokenUser, &current, sizeof current, &size);
    CloseHandle(token);
    return ok && EqualSid(current.info.User.Sid, game.info.User.Sid);
}

Target find_game() {
    Target t;
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE)
        return {};
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof entry;
    for (bool more = Process32FirstW(snapshot, &entry); more; more = Process32NextW(snapshot, &entry)) {
        if (_wcsicmp(entry.szExeFile, L"Dwarf Fortress.exe") != 0)
            continue;
        t.pid = int(entry.th32ProcessID);
        t.process.reset(OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, FALSE, t.pid));
        if (t.process && same_user(t.process.get()))
            break;
        t.process.reset();
    }
    CloseHandle(snapshot);
    if (!t.process)
        return t;
    // Resolve the image path and relocated base from the same read-only handle.
    std::wstring path(32768, L'\0');
    DWORD len = DWORD(path.size()), needed = 0;
    HMODULE module = nullptr;
    if (!QueryFullProcessImageNameW(t.process.get(), 0, path.data(), &len) ||
        !EnumProcessModules(t.process.get(), &module, sizeof module, &needed) || !module)
        return {};
    path.resize(len);
    t.path = path;
    t.base = reinterpret_cast<Addr>(module);
    return t;
}
#else
Target find_game() {
    for (auto &entry : fs::directory_iterator("/proc")) {
        auto path = entry.path();
        std::string pid = path.filename(), line;
        if (pid.find_first_not_of("0123456789") != std::string::npos)
            continue;
        struct stat st{};
        if (stat(path.c_str(), &st) || st.st_uid != getuid())
            continue;
        std::ifstream comm(path / "comm");
        if (!std::getline(comm, line) || !line.starts_with("Dwarf Fortress"))
            continue;
        std::ifstream maps(path / "maps");
        while (std::getline(maps, line)) {
            if (!line.ends_with("/Dwarf Fortress.exe") || line.find(" 00000000 ") == std::string::npos)
                continue;
            auto pos = line.find('/');
            if (pos != std::string::npos)
                return {std::stoi(pid), std::stoull(line, nullptr, 16), line.substr(pos)};
        }
    }
    return {};
}
#endif

struct Lost {};
struct Map {
    Addr index = 0;
    int x = 0, y = 0, z = 0;
    uint64_t key = 0;
    bool operator==(const Map &) const = default;
    bool inside(int i, int j, int k) const {
        return i >= 0 && j >= 0 && k >= 0 && i < x && j < y && k < z;
    }
};
struct BlockData {
    uint16_t tile[256];
    uint32_t designation[256], occ[256];
};
static_assert(sizeof(BlockData) == 2560);

struct Reader {
    const Target &target;
    Addr base, world;
    Map map;
    std::unordered_map<Addr, std::string> names;
    std::unordered_map<int, SceneBlock> cache;
    std::unordered_map<int, HiddenRows> hidden_cache;
    Bytes previous_objects, previous_looks, previous_statues, previous_engravings;
    std::vector<bool> humanoid;
    std::unordered_map<int32_t,Bytes> profiles;
    bool first_objects = true;
    int count_x = 0, count_y = 0;
    std::vector<Addr> pointers;
    std::vector<int> order;
    explicit Reader(const Target &t) : target(t), base(t.base), world(base + df::world) {}
#ifdef _WIN32
    bool accessible() const { return target.process != nullptr; }
    bool read_memory(Addr a, void *p, size_t n) const {
        SIZE_T copied = 0;
        return ReadProcessMemory(target.process.get(), reinterpret_cast<const void *>(a), p, n, &copied) &&
               copied == n;
    }
#else
    int fd = open(("/proc/" + std::to_string(target.pid) + "/mem").c_str(), O_RDONLY | O_CLOEXEC);
    ~Reader() {
        if (fd >= 0)
            close(fd);
    }
    bool accessible() const { return fd >= 0; }
    bool read_memory(Addr a, void *p, size_t n) const {
        return pread(fd, p, n, off_t(a)) == ssize_t(n);
    }
#endif
    bool copy(Addr a, void *p, size_t n) const {
        return a >= 0x10000 && a < 0x800000000000ULL && read_memory(a, p, n);
    }
    template <typename T> T get(Addr a) const {
        T t{};
        if (!copy(a, &t, sizeof t))
            throw Lost{};
        return t;
    }
    std::vector<Addr> vector_at(Addr p, size_t limit) const {
        return values<Addr>(p,limit);
    }
    // MSVC RTTI type descriptor is image-relative. Never call game virtual methods.
    std::string type(Addr table) {
        if (auto it = names.find(table); it != names.end())
            return it->second;
        if (table < base + 8 || table >= base + 0x2734000)
            return {};
        Addr locator = get<Addr>(table - 8);
        if (locator < base || locator >= base + 0x2734000)
            return {};
        auto rva = get<uint32_t>(locator + 12);
        char tag[96]{};
        if (rva > 0x2734000 || !copy(base + rva + 16, tag, 95))
            return {};
        std::string name(tag);
        if (!name.starts_with(".?AV") || !name.ends_with("st@@"))
            return {};
        return names[table] = name.substr(4, name.size() - 8);
    }
    Map current() const {
        auto [game, mode] = get<std::array<int, 2>>(base + df::game);
        if (mode != 0 || (game != 0 && game != 3 && game != 7 && game != 8))
            return {};
        auto [x, y, z] = get<std::array<int, 3>>(world + df::dim);
        Addr p = get<Addr>(world + df::index);
        if (!p || x < 16 || y < 16 || z < 1 || x % 16 || y % 16 || x > 1024 || y > 1024 || z > 2048 ||
            int64_t(x) * y * z > 160000000)
            return {};
        auto key=get<uint64_t>(world+df::save+32);
        auto save=get<std::array<char,32>>(world+df::save);
        auto len=at<size_t>(save.data(),16),cap=at<size_t>(save.data(),24);
        if(len<=64&&len<=cap){
            std::array<char,64> bytes{};
            if(cap<16)memcpy(bytes.data(),save.data(),len);
            else if(len&&!copy(at<Addr>(save.data(),0),bytes.data(),len))throw Lost{};
            for(size_t i=0;i<len;++i)key=(key^uint8_t(bytes[i]))*1099511628211ULL;
        }
        return {p,x,y,z,key};
    }
    std::array<int, 3> camera() const {
        auto v = get<std::array<int16_t, 7>>(world + df::view);
        return {std::clamp(v[4] + (v[2] - v[0]) / 2, 0, map.x - 1),
                std::clamp(v[5] + (v[3] - v[1]) / 2, 0, map.y - 1), std::clamp<int>(v[6], 0, map.z - 1)};
    }
    void header(bool reset) {
        auto [cx, cy, cz] = camera();
        Bytes buf;
        for (int n : {target.pid, map.x, map.y, map.z, cx, cy, cz,
                      int(get<uint8_t>(base + df::pause) != 0), int(reset)})
            append(buf, n);
        auto str = get<std::array<char, 32>>(world + df::save);
        size_t len = at<size_t>(str.data(), 16);
        char tag[65]{};
        if (len <= 64) {
            if (at<size_t>(str.data(), 24) < 16 && len <= 15)
                memcpy(tag, str.data(), len);
            else if (!copy(at<Addr>(str.data(), 0), tag, len))
                tag[0] = 0;
            for (char c : tag) {
                if (!c)
                    break;
                if (isalnum((unsigned char)c) || c == '_' || c == '-')
                    buf.push_back(c);
            }
        }
        send('H', buf);
        // A tag may have lost non-ASCII characters. Keep only a digest of
        // the save key and the original save identifier on the wire.
        uint64_t digest = map.key;
        for (int n : {map.x, map.y, map.z})
            digest = (digest ^ uint32_t(n)) * 1099511628211ULL;
        Bytes identity;
        append(identity, digest);
        transport::enqueue('G', identity);
    }
    int slot(int bx, int by, int z) const {
        return (z * count_y + by) * count_x + bx;
    }
    void refresh_index() {
        std::vector<Addr> xs(count_x), ys(count_y), zs(map.z);
        if (!copy(map.index, xs.data(), 8 * count_x))
            throw Lost{};
        for (int bx = 0; bx < count_x; bx++) {
            if (xs[bx] && !copy(xs[bx], ys.data(), 8 * count_y))
                throw Lost{};
            for (int by = 0; by < count_y; by++) {
                bool valid = xs[bx] && ys[by];
                if (valid && !copy(ys[by], zs.data(), 8 * map.z))
                    throw Lost{};
                for (int z = 0; z < map.z; z++)
                    pointers[slot(bx, by, z)] = valid ? zs[z] : 0;
            }
        }
    }
    // MSVC string at creature_raw.creature_id. Transmit only the raw token,
    // never string capacity bytes or unused object storage.
    void species() {
        Bytes out;
        auto list = vector_at(world + 0x11b578, 65536);
        humanoid.clear();
        profiles.clear();
        fabrics.clear();
        feature_indices.clear();
        for (Addr p : list) {
            char text[96]{};
            std::array<char, 32> raw{};
            size_t length = 0;
            if (copy(p, raw.data(), raw.size())) {
                length = at<size_t>(raw.data(), 16);
                auto cap = at<size_t>(raw.data(), 24);
                if (length >= sizeof text || length > cap)
                    length = 0;
                else if (cap < 16)
                    memcpy(text, raw.data(), length);
                else if (!copy(at<Addr>(raw.data(), 0), text, length))
                    length = 0;
            }
            for (size_t i = 0; i < length; i++)
                if (!isalnum(static_cast<unsigned char>(text[i])) && text[i] != '_')
                    text[i] = '_';
            out.insert(out.end(), text, text + length);
            out.push_back(10);
            std::string token(text,length);
            humanoid.push_back(token == "DWARF" || token == "HUMAN" || token == "ELF" ||
                               token == "GOBLIN" || token == "KOBOLD");
        }
        send('R', out);
    }
    void reset(Map m) {
        map = m;
        revisions.clear();
        surveys.clear();survey_cursor=0;
        airReadings.clear();
        sent_units.clear();
        recent_units.clear();recent_objects.clear();recent_works.clear();profiles.clear();
        gates.clear();
        members={};
        retry.clear();
        previous_fires.clear();
        previous_use.clear();
        full_units = true;
        far_cursor = 0;
        windows = {};
        selected_blocks.clear();
        finishes.clear();missingFinishes.clear();
        gate_sources.clear();
        first_objects = true;
        cache.clear();
        trees.clear();
        hidden_cache.clear();
        previous_objects.clear();
        previous_statues.clear();
        previous_engravings.clear();
        previous_looks.clear();
        count_x = m.x / 16;
        count_y = m.y / 16;
        pointers.resize(count_x * count_y * m.z);
        refresh_index();
        auto [x, y, z] = camera();
        order.clear();
        for (int d = 0; d < m.z; d++)
            for (int level : {z - d, z + d}) {
                if (level < 0 || level >= m.z)
                    continue;
                for (int j = 0; j < count_y; j++)
                    for (int i = 0; i < count_x; i++)
                        order.push_back(slot(i, j, level));
                if (d == 0)
                    break;
            }
        header(true);
        species();
        palette.clear();
        new_materials.clear();
        geology.clear();
        cavern_regions.clear();
        constructions.clear();
        lava_index = -1;
        try {
            auto minerals = vector_at(world+0x11b3d8,65536);
            for (size_t i=0;i<minerals.size();++i)
                if (flag(minerals[i]+0x38,0)) { lava_index=int(i); break; }
        } catch (const Lost &) {}
        art_catalog();
    }
    bool exposed(int x, int y, int z) const {
        if (!map.inside(x, y, z))
            return false;
        auto p = pointers[slot(x / 16, y / 16, z)];
        uint32_t d;
        return p && copy(p + 0x2a0 + 4 * ((x % 16) * 16 + y % 16), &d, 4) && !(d & 512);
    }

    // Steam 53.17 df.veg.xml. A plant owns just the occupied cells of each
    // centred layer, not its whole bounding box. Neighbouring crowns overlap.
    struct TreeCell {
        // A blocked fork still owns the wood when a neighbouring crown
        // overlaps it. An unblocked trunk wins if both claim the same cell.
        enum Part : uint16_t { empty, incidental, leaf, branch, blocked_trunk, trunk };
        static constexpr Part body_part(unsigned flags) {
            if (!(flags & 0x7f)) return empty;
            if (flags & 1) return flags & 0x80 ? blocked_trunk : trunk;
            if (flags & 0x80) return incidental;
            return flags & 0x3e ? branch : leaf;
        }
        // D packets use only the low 12 bits of the material word for IDs.
        // Tag the visible wood itself, even if the layer below is hidden.
        enum Layer : uint16_t { unknown = 0, base = 1 << 12, upper = 1 << 13 };
        uint16_t species = 0, cap = 0;
        uint32_t tree_id=0, cap_id=0;
        Part priority = empty;
        Layer layer = unknown;
    };
    std::vector<bool> has_cap;
    using TreeBlocks = std::unordered_map<int, std::array<TreeCell, 256>>;
    TreeBlocks trees;
    void refresh_trees() {
        TreeBlocks next;
        std::array<Addr, 128> layers;
        std::array<uint16_t, 64*64> body;
        std::array<uint8_t, 64*64> roots;
        for (auto off : {df::dry_trees, df::wet_trees}) {
            std::vector<Addr> list;
            try { list = vector_at(world + off, 2000000); }
            catch (const Lost &) { return; } // Try again on the next full sweep.
            for (auto p : list) {
                std::array<uint8_t, 72> plant;
                if (!copy(p, plant.data(), plant.size())) continue;
                int species = at<int16_t>(&plant, 2);
                int x = at<int16_t>(&plant, 4), y = at<int16_t>(&plant, 6), z = at<int16_t>(&plant, 8);
                if (species < 0 || species >= 1024 - 16 || size_t(species) >= has_cap.size() ||
                    !map.inside(x, y, z)) continue;
                auto tree = at<Addr>(&plant, 64);
                uint32_t tree_id=uint32_t(x+y*map.x+z*map.x*map.y)+1;
                tree_id=(tree_id^(tree_id>>16))*0x7feb352dU;
                auto mark = [&](int a, int b, int h, TreeCell::Part priority) {
                    if (!map.inside(a, b, h)) return;
                    auto &cell = next[slot(a/16, b/16, h)][(b%16)*16 + a%16];
                    // DF reuses the branch/leaf flags for caps. A leaf and
                    // a cap can both claim one square; the visible tile wins.
                    if (has_cap[species] && (priority == TreeCell::leaf || priority == TreeCell::branch)) {
                        cell.cap = uint16_t(species + 16);
                        cell.cap_id=tree_id;
                    } else if (priority > cell.priority) {
                        cell.tree_id=tree_id;
                        cell.species = uint16_t(species + 16);
                        cell.priority = priority;
                        cell.layer = tree && priority >= TreeCell::blocked_trunk
                            ? (h == z ? TreeCell::base : TreeCell::upper) : TreeCell::unknown;
                    }
                };
                if (!tree) {
                    mark(x, y, z, TreeCell::trunk); // sapling
                    continue;
                }
                std::array<uint8_t, 68> info;
                if (!copy(tree, info.data(), info.size())) continue;
                int w = at<int32_t>(&info, 44), d = at<int32_t>(&info, 48);
                if (w < 1 || d < 1 || w > 64 || d > 64) continue;
                for (bool root : {false, true}) {
                    int height = at<int32_t>(&info, root ? 64 : 40);
                    if (height <= 0 || height > int(layers.size()) ||
                        !copy(at<Addr>(&info, root ? 56 : 0), layers.data(), height * sizeof(Addr))) continue;
                    for (int k = 0; k < height; ++k) {
                        int h = root ? z - 1 - k : z + k;
                        if (h < 0 || h >= map.z) break;
                        if (root ? !copy(layers[k], roots.data(), w*d) : !copy(layers[k], body.data(), 2*w*d))
                            continue;
                        for (int j = 0; j < w*d; ++j) {
                            auto part = root ? (roots[j] & 1 ? TreeCell::incidental : TreeCell::empty)
                                             : TreeCell::body_part(body[j]);
                            if (part != TreeCell::empty)
                                mark(x - w/2 + j%w, y - d/2 + j/w, h, part);
                        }
                    }
                }
            }
        }
        trees.swap(next);
    }

    static bool mushroom_tile(unsigned t) {
        return (t >= 7 && t <= 18) || (t >= 20 && t <= 23) || t == 31 || t == 33 ||
               t == 48 || t == 64 || t == 66 || t == 68 || t == 69 || t == 77 || t == 78 ||
               (t >= 84 && t <= 88) || (t >= 117 && t <= 130) || (t >= 157 && t <= 171) || t == 226;
    }
    static bool tree_tile(unsigned t) {
        return (t >= 91 && t <= 116) || (t >= 131 && t <= 156) || (t >= 175 && t <= 214) ||
               (t >= 216 && t <= 225) || t == 227 || t == 388;
    }
    // feature_global also covers the magma sea and underworld. Resolve
    // feature_layer_type once per region, never by an absolute elevation.
    std::unordered_map<int, bool> cavern_regions;
    bool cavern_block(Addr block, const BlockData &raw) {
        try {
            auto [index, square] = get<std::array<int32_t, 2>>(block + df::global_feature);
            if (index < 0) return false;
            // Mining may clear feature_global on a particular floor. Use the
            // layer square, or an exposed feature tile if the square is unset.
            if (square < 0 && std::none_of(std::begin(raw.designation), std::end(raw.designation),
                    [](uint32_t d) { return !(d & 512) && (d & (1u << 29)); }))
                return false;
            if (auto it = cavern_regions.find(index); it != cavern_regions.end()) return it->second;
            auto data = get<Addr>(world + df::world_data);
            auto region = entry(data + df::underground_regions, index);
            bool cavern = get<int16_t>(region) == 0; // SUBTERRANEAN
            cavern_regions.emplace(index, cavern);
            return cavern;
        } catch (const Lost &) {
            return false;
        }
    }
    static bool floor_tile(unsigned t) {
        return t == 2 || (t >= 43 && t <= 47) || t == 89 || t == 90 ||
               (t >= 238 && t <= 240) || (t >= 254 && t <= 258) || t == 263 ||
               (t >= 332 && t <= 355) || (t >= 361 && t <= 380) || (t >= 383 && t <= 386) ||
               (t >= 390 && t <= 397) || (t >= 437 && t <= 440) || (t >= 473 && t <= 476) ||
               t == 489 || (t >= 515 && t <= 604);
    }
#include "interest.inc"
    void terrain(bool full) {
        if (full) {
            refresh_index();
            refresh_trees();
        }
        refresh_constructions();
        if (full||surveys.empty()) survey_grid();
        for(int id:select_blocks()){
            BlockData raw{};
            auto ptr=pointers[id];
            auto tick=get<uint32_t>(world+df::frame);
            SceneBlock block;
            auto &cells = block.cells;
            HiddenRows hidden{};
            if (auto p = pointers[id]) {
                if (!copy(p + 0xa0, &raw, sizeof raw)) {
                    Bytes failed;
                    append(failed,wire::Page{uint16_t(id%count_x),uint16_t(id/count_x%count_y),uint16_t(id/count_x/count_y),{},{}});
                    transport::enqueue('D',failed,wire::Unavailable);
                    air(id,0,hidden,tick);
                    continue;
                }
                const auto built = constructions.find(id);
                const auto planted = trees.find(id);
                const Layers *layers = nullptr;
                std::array<int32_t,256> veins{};
                bool have_veins = false;
                std::array<int16_t, 256> edge;
                bool classified = false, cavern = false, have_edge = false;
                for (int i = 0; i < 256; i++) {
                    uint32_t d = raw.designation[i], t = raw.tile[i], o = raw.occ[i];
                    if (d & 512) {
                        // Report visibility only. No tile type, material or liquid from hidden cells.
                        hidden[i % 16] |= uint16_t(1u << (i / 16));
                        continue;
                    }
                    if ((t == 0 || t == 32 || t == 1) && !(d & 7)) {
                        // Preserve the sky flag even on empty cells.
                        if (d & (1 << 16)) cells[(i % 16) * 16 + i / 16] = 1 << 20;
                        continue;
                    }
                    // DF [x][y] -> row-major [y][x]. Retain liquid AND solid.
                    int cell = (i % 16) * 16 + i / 16;
                    // D bits 22..31: 0..15 are geology, 16+ indexes
                    // the J plant table. Keep the sapling's soil material.
                    uint32_t detail = (d >> 10) & 15;
                    if (planted != trees.end()) {
                        const auto &owner = planted->second[cell];
                        if (owner.species && tree_tile(t)) {
                            detail = owner.species;
                            block.materials[cell] = owner.layer;
                            block.plants[cell]=owner.tree_id;
                        } else if (owner.cap && mushroom_tile(t)) {
                            detail = owner.cap;
                            block.plants[cell]=owner.cap_id;
                        }
                    }
                    cells[cell] = t | ((d & 7) << 16) | ((d & (1 << 21)) >> 2) |
                                                    ((d & (1 << 16)) << 4) | ((o & 128) << 14) |
                                                    (detail << 22);
                    auto &id_out = block.materials[cell];
                    switch (substrate(t)) {
                    case Lava:
                        id_out = finish_id(0,lava_index);
                        break;
                    case Built:
                        if (built != constructions.end()) {
                            auto [type, index] = built->second[cell];
                            id_out = finish_id(type, index);
                        }
                        break;
                    case Vein:
                        if (!have_veins) {
                            read_veins(p, veins);
                            have_veins = true;
                        }
                        id_out = finish_id(0, veins[cell]);
                        break;
                    case Layer: {
                        if (!layers) layers = &block_layers(p);
                        const unsigned biome = (d >> 17) & 15;
                        if (biome < 9) id_out = finish_id(0, (*layers)[biome][(d >> 10) & 15]);
                        break;
                    }
                    default: break;
                    }
                    if (floor_tile(t) && (d & (1 << 15)) && !(d & (1 << 16))) {
                        if (!classified) {
                            classified = true;
                            cavern = cavern_block(p, raw);
                            have_edge = !cavern && copy(p + df::map_edge_distance, edge.data(), sizeof edge);
                        }
                        // DF records zero edge distance in dug tunnels. Exclude
                        // natural features, sunlit ground and unreadable distances.
                        constexpr uint32_t natural = (1u << 28) | (1u << 29) | (1u << 14);
                        if (cavern) id_out |= wire::Cavern;
                        else if (have_edge && !edge[i] && !(d & natural)) id_out |= wire::Excavated;
                    }
                }
            }
            if(ptr) air(id,delta(id,block,hidden,&raw,ptr,tick) ? ptr : 0,hidden,tick);
            else if(revisions.erase(id)){
                cache.erase(id);hidden_cache.erase(id);airReadings.erase(id);
                Bytes erased;append(erased,wire::Page{uint16_t(id%count_x),uint16_t(id/count_x%count_y),uint16_t(id/count_x/count_y),{},{}});
                transport::enqueue('D',erased,wire::Erase);
            }
        }
    }

    std::string short_string(Addr p, size_t limit) const {
        auto s = get<std::array<char, 32>>(p);
        size_t n = at<size_t>(s.data(),16), cap = at<size_t>(s.data(),24);
        if (!n || n > limit || n > cap) return {};
        std::string name(n, ' ');
        if (cap < 16) memcpy(name.data(), s.data(), n);
        else if (!copy(at<Addr>(s.data(),0), name.data(), n)) return {};
        return name;
    }
    std::string raw_token(Addr p, bool normalize = false) const {
        auto name = short_string(p,95);
        for (char &c : name) {
            if (normalize && (c==' ' || c=='-' || c=='\'')) c='_'; // LAPIS LAZULI, CUSTARD-APPLE
            if (!isalnum(static_cast<unsigned char>(c)) && c != '_') return {};
        }
        return name;
    }
    template<class T> std::vector<T> values(Addr p, size_t limit = 1024) const {
        auto [a, b, c] = get<std::array<Addr, 3>>(p);
        if (b < a || c < b || (b-a)%sizeof(T) || (b-a)/sizeof(T) > limit) throw Lost{};
        std::vector<T> vec((b-a)/sizeof(T));
        if (a != b && !copy(a, vec.data(), b-a)) throw Lost{};
        return vec;
    }
    Addr entry(Addr vec, int index) const {
        auto [a, b, c] = get<std::array<Addr, 3>>(vec);
        if (index < 0 || b < a || c < b || (b-a)%8 || size_t(index) >= (b-a)/8) throw Lost{};
        return get<Addr>(a+index*8);
    }
    Addr material(int t, int i) const {
        if (t == 0) return entry(world+0x11b3d8,i)+0x1a8;
        if (t >= 19 && t < 219) return entry(entry(world+0x11b578,i)+0x1f0,t-19);
        if (t >= 419 && t < 619) return entry(entry(world+0x11b408,i)+0x2a0,t-419);
        if (t < 0 || t >= 659) throw Lost{};
        return get<Addr>(world+0x126c38+t*8);
    }
    // Colour indices refer to world.raws.descriptors, not a fixed RGB palette.
    int32_t rgb(int index) const {
        if (index < 0) return -1;
        auto table = world+0x125bc8;
        auto [a,b,c] = get<std::array<Addr,3>>(table);
        if (b < a || c < b || size_t(index) >= (b-a)/sizeof(Addr)) return -1;
        auto color = get<std::array<int32_t,3>>(get<Addr>(a+index*8)+0x74);
        for (int c : color)
            if (c < 0 || c > 255) return -1;
        return color[0]*65536 + color[1]*256 + color[2];
    }
    struct Fabric {
        std::string token, source;
        int32_t color = -1;
    };
    std::unordered_map<uint64_t,Fabric> fabrics;
    Fabric fabric(int16_t t, int32_t i) {
        uint64_t key = uint64_t(uint16_t(t)) << 32 | uint32_t(i);
        if (auto it = fabrics.find(key); it != fabrics.end()) return it->second;
        Addr m = material(t,i);
        Fabric f{raw_token(m), {}};
        // state_color stores a pattern index. Non-solid patterns can be
        // outside the colour table (for instance a mottled shell covering).
        auto pattern = get<int32_t>(m+0x9c);
        if (pattern >= 0) {
            auto colors = values<int16_t>(entry(world+0x125bf8,pattern)+0x20);
            if (!colors.empty()) f.color = rgb(colors.front());
        }
        if (t == 0) f.source = raw_token(entry(world+0x11b3d8,i),true);
        if (t >= 19 && t < 219) f.source = raw_token(entry(world+0x11b578,i));
        if (t >= 419 && t < 619) f.source = raw_token(entry(world+0x11b408,i));
        return fabrics[key] = f;
    }
    // Art references can point to a lazy, unloaded chunk. Only the referenced
    // numbered art file in this fortress is eligible, never world.sav.
    std::unordered_set<int32_t> art_files;
    std::unordered_map<uint64_t,Bytes> live_art;
    std::unordered_map<int32_t,Addr> loaded_chunks;
    static void put_token(Bytes &out, const std::string &s) {
        append(out,uint8_t(s.size()));
        out.insert(out.end(),s.begin(),s.end());
    }

    // Only intern materials reached from exposed tiles or visible objects.
    // Zero means unresolved. IDs are stable for the lifetime of this map.
    std::unordered_map<uint64_t,uint16_t> palette;
    Bytes new_materials;
    int lava_index = -1;
    bool flag(Addr array, int bit) const {
        auto bytes = get<Addr>(array);
        return bytes && get<int32_t>(array+8) > bit/8 && (get<uint8_t>(bytes+bit/8) & (1 << (bit%8)));
    }
    uint16_t finish_id(int16_t t, int32_t index) {
        if (t < 0 || t >= 659 || (t == 0 && index < 0)) return 0;
        const auto key = uint64_t(uint16_t(t)) << 32 | uint32_t(index);
        if (auto it = palette.find(key); it != palette.end()) return it->second;
        if (palette.size() >= 4095) return 0;
        try {
            // A historical figure material refers to an individual, whose
            // race supplies the corresponding creature material definition.
            int mt=t, mi=index;
            if (t>=219 && t<419) {
                auto [a,b,c] = get<std::array<Addr,3>>(world+0x128828);
                if (b<a || c<b || (b-a)%8 || (b-a)/8>2000000) return 0;
                while (a<b) {
                    auto mid=a+((b-a)/16)*8;
                    auto figure=get<Addr>(mid);
                    int id=get<int32_t>(figure+0xe0);
                    if (id==index) {
                        mt=t-200;
                        mi=get<int16_t>(figure+2);
                        break;
                    }
                    if (id<index) a=mid+8; else b=mid;
                }
                if (mt==t) return 0;
            }
            auto f = fabric(mt,mi);
            if (f.token.empty() && f.source.empty()) return 0;
            const auto flags = material(mt,mi) + 0x290;
            // material_flags / inorganic_flags in df.d_basics.xml and df.matgloss.xml.
            uint8_t family = 0;
            if (flag(flags,23)) family = 1; // wood
            else if (flag(flags,47)) family = 2; // metal
            else if (flag(flags,48) || flag(flags,49)) family = 3; // gem / glass
            else if (flag(flags,24) || flag(flags,30) || flag(flags,62)) family = 4;
            else if (flag(flags,29)) family = 5; // leather
            else if (t == 0) {
                const auto mineral = entry(world+0x11b3d8,index)+0x38;
                if (flag(mineral,13)) family = 6; // sand
                else if (flag(mineral,11) || flag(mineral,17)) family = 7; // soil
                else if (flag(mineral,9)) family = 8; // ore
                else family = 9; // stone
            }
            auto id = uint16_t(palette.size()+1);
            palette.emplace(key,id);
            append(new_materials,id);
            append(new_materials,t);
            append(new_materials,index);
            append(new_materials,f.color);
            append(new_materials,family);
            put_token(new_materials,f.token);
            put_token(new_materials,f.source);
            return id;
        } catch (const Lost &) {
            return 0; // A missing raw must not make a visible object disappear.
        }
    }
    // Steam 53.17 tiletype.material runs (df.d_basics.xml). Do not report
    // the host layer as the material of a tree, feature, ice or missing vein.
    enum Substrate { Other, Built, Vein, Layer, Lava };
    static Substrate substrate(unsigned t) {
        auto in = [t](unsigned a, unsigned b) { return t >= a && t <= b; };
        if (in(473,479) || in(489,514) || in(590,604) || in(680,694)) return Built;
        if (in(36,38) || t==44 || t==80 || t==234 || in(265,283) || t==322 || in(324,327) ||
            in(336,339) || t==399 || in(405,408) || in(530,544) || in(620,634)) return Lava;
        if (t==46 || in(58,60) || t==82 || t==236 || in(413,445) || in(560,574) || in(650,664))
            return Vein;
        if (in(2,3) || t==34 || in(39,41) || t==43 || in(49,57) || t==65 || t==79 || in(89,90) ||
            in(172,174) || t==215 || t==227 || in(229,233) || t==237 || t==257 || t==261 ||
            in(303,321) || in(332,335) || in(344,355) || in(361,380) || in(383,386) ||
            in(388,398) || in(401,404) || in(465,472) || in(515,529) || in(605,619)) return Layer;
        return Other;
    }
    struct MaterialRef { int16_t type = -1; int32_t index = -1; };
    std::unordered_map<int,std::array<MaterialRef,256>> constructions;
    void refresh_constructions() {
        // world.event.constructions contains the finished walls and floors,
        // distinct from building_construction (the unfinished job).
        decltype(constructions) next;
        try {
            for (auto p : vector_at(world+0x150,2000000)) {
                uint8_t rec[16];
                if (!copy(p,rec,sizeof rec)) continue;
                int x=at<int16_t>(rec,0), y=at<int16_t>(rec,2), z=at<int16_t>(rec,4);
                if (map.inside(x,y,z))
                    next[slot(x/16,y/16,z)][(y%16)*16+x%16] = {at<int16_t>(rec,10),at<int32_t>(rec,12)};
            }
            constructions.swap(next);
        } catch (const Lost &) {} // Retry next sweep if DF was resizing the list.
    }

    using Layers = std::array<std::array<int32_t,16>,9>;
    std::unordered_map<Addr,Layers> geology;
    const Layers &block_layers(Addr p) {
        if (auto it=geology.find(p); it!=geology.end()) return it->second;
        static const auto missing = [] { Layers l; for (auto &row:l) row.fill(-1); return l; }();
        auto result = missing;
        try {
            auto [rx,ry] = get<std::array<int16_t,2>>(p+0x8e);
            auto shifts = get<std::array<uint8_t,9>>(p+0x1fa0);
            auto data = get<Addr>(world+df::world_data);
            auto [width,height] = get<std::array<int32_t,2>>(data+0xa0);
            if (rx<0 || rx>=width || ry<0 || ry>=height) return missing;
            auto regions = get<Addr>(data+0x2b0);
            for (int i=0;i<9;++i) {
                int offset = shifts[i];
                if (offset>8) continue;
                auto earlier = std::find(shifts.begin(),shifts.begin()+i,offset);
                if (earlier!=shifts.begin()+i) {
                    result[i] = result[earlier-shifts.begin()];
                    continue;
                }
                int x=std::clamp(rx+offset%3-1,0,width-1), y=std::clamp(ry+offset/3-1,0,height-1);
                int g=get<int16_t>(get<Addr>(regions+8*x)+0x70*y+0x68);
                if (g<0) continue;
                auto layers=vector_at(entry(data+0x268,g)+8,16);
                for (size_t j=0;j<layers.size();++j) result[i][j]=get<int32_t>(layers[j]+4);
            }
        } catch (const Lost &) { return missing; }
        return geology.emplace(p,result).first->second;
    }
    void read_veins(Addr block, std::array<int32_t,256> &result) {
        result.fill(-1);
        try {
            for (auto event : vector_at(block+8,4096)) {
                if (type(get<Addr>(event))!="block_square_event_mineral") continue;
                auto index=get<int32_t>(event+8);
                auto mask=get<HiddenRows>(event+12);
                // tile_bitmask is row-major even though designation is [x][y].
                for (int y=0;y<16;++y)
                    for (int x=0;x<16;++x)
                        if (mask[y] & (1u<<x)) result[16*y+x]=index;
            }
        } catch (const Lost &) {}
    }
    void art_catalog() {
        art_files.clear();
        live_art.clear();
        loaded_chunks.clear();
        Bytes catalog;
        has_cap.clear();
        for (auto off : {0x125be0,0x11b408}) {
            auto list = vector_at(world+off,65536);
            append(catalog,uint32_t(list.size()));
            for (auto p : list) {
                put_token(catalog,raw_token(p, off == 0x11b408));
                if (off == 0x11b408) has_cap.push_back(flag(p+0x40,6)); // TREE_HAS_MUSHROOM_CAP
            }
        }
        send('J',catalog);
    }
    void publish_art(const Bytes &payload) {
        send('I',payload);
        // A previously unresolved reference can now be drawn, even when
        // the item and its position have not changed.
        previous_looks.clear();
        if (!previous_statues.empty()) first_objects = true;
    }
    void load_art_file(int32_t id) {
        if (id < 0 || art_files.contains(id)) return;
        auto str = get<std::array<char,32>>(world+df::save);
        auto n = at<size_t>(str.data(),16), cap = at<size_t>(str.data(),24);
        if (!n || n>64 || n>cap) return;
        std::string folder(n,' ');
        if (cap<16) memcpy(folder.data(),str.data(),n);
        else if (!copy(at<Addr>(str.data(),0),folder.data(),n)) return;
        for (unsigned char c : folder)
            if (!isalnum(c) && c!=' ' && c!='_' && c!='-') return;
        std::vector<fs::path> roots;
#ifdef _WIN32
        if (auto app = _wgetenv(L"APPDATA"))
            roots.push_back(fs::path(app)/"Bay 12 Games"/"Dwarf Fortress"/"save");
#else
        auto steam = target.path.parent_path().parent_path().parent_path();
        roots.push_back(steam/"compatdata/975370/pfx/drive_c/users/steamuser/AppData/Roaming/Bay 12 Games/Dwarf Fortress/save");
#endif
        roots.push_back(target.path.parent_path()/"save");
        auto file = "art_image-"+std::to_string(id)+".dat";
        for (const auto &root : roots) {
            std::error_code ec;
            if (!fs::is_directory(root/folder,ec)) continue;
            for (const auto &dir : {root/"current",root/folder}) {
                std::ifstream input(dir/file,std::ios::binary|std::ios::ate);
                if (!input) continue;
                auto size = input.tellg();
                if (size < 16 || size > 2097152) continue;
                Bytes payload;
                append(payload,id);
                append(payload,int16_t(-1));
                payload.resize(6+size_t(size));
                if (!input.seekg(0).read(reinterpret_cast<char*>(payload.data()+6),size)) continue;
                if (at<int32_t>(payload.data(),6)!=0xe12) continue;
                publish_art(payload);
                art_files.insert(id);
                return;
            }
        }
    }
    // Match the element / predicate prefix on disk for art created since
    // the last save. Nothing is requested from the DF UI or written back.
    void image_reference(int32_t id, int16_t sub) {
        if (id<0 || sub<0 || sub>=500) return;
        auto key = (uint64_t(id)<<16) | uint16_t(sub);
        auto it = loaded_chunks.find(id);
        if (it == loaded_chunks.end()) {
            if (!live_art.contains(key)) load_art_file(id);
            return;
        }
        auto image = get<Addr>(it->second+8+sub*8);
        if (!image) { load_art_file(id); return; }
        auto elements = vector_at(image,1024);
        auto properties = vector_at(image+24,1024);
        Bytes payload;
        append(payload,id);
        append(payload,sub);
        append(payload,uint8_t(1));
        append(payload,get<int32_t>(image+0x30));
        append(payload,int32_t(elements.size()));
        for (auto e : elements) {
            auto name = type(get<Addr>(e));
            int kind = name=="art_image_element_creature" ? 0 : name=="art_image_element_plant" ? 1 :
                       name=="art_image_element_tree" ? 2 : name=="art_image_element_shape" ? 3 :
                       name=="art_image_element_item" ? 4 : -1;
            if (kind < 0) return;
            append(payload,kind);
            append(payload,get<int32_t>(e+8));
            append(payload,get<int32_t>(e+16));
            if (kind==0 || kind==3) append(payload,get<int16_t>(e+20));
            if (kind==0) append(payload,get<int32_t>(e+24));
            if (kind==4) append(payload,get<std::array<uint8_t,12>>(e+20));
        }
        append(payload,int32_t(properties.size()));
        for (auto p : properties) {
            bool transitive = type(get<Addr>(p))=="art_image_property_transitive_verb";
            append(payload,int32_t(transitive ? 0 : 1));
            append(payload,int32_t(0));
            append(payload,get<int32_t>(p+24));
            if (transitive) append(payload,get<int32_t>(p+28));
            append(payload,get<int16_t>(p+(transitive?32:28)));
        }
        if (live_art[key]!=payload) {
            publish_art(payload);
            live_art[key]=std::move(payload);
        }
    }
    // Steam 53.17 world.event.engravings (df.event.xml). A finished engraving
    // is independent of tiletype, including on player-built floors.
    void floor_engravings() {
        Bytes out;
        decltype(recent_works) rows;
        std::unordered_set<uint64_t> requested;
        for (auto p : vector_at(world + df::engravings, 2000000)) {
            uint8_t data[36];
            if (!copy(p, data, sizeof data)) {
                if(auto it=recent_works.find(p);it!=recent_works.end()){
                    auto xyz=at<std::array<int16_t,3>>(it->second.data(),0);
                    if(exposed(xyz[0],xyz[1],xyz[2])){
                        rows.emplace(*it);
                        append(out,it->second);
                    }
                }
                continue;
            }
            auto flags = at<uint32_t>(data, 20);
            if(!(flags & 0x3df)) continue;
            auto pos = at<std::array<int16_t, 3>>(data, 12);
            if (!exposed(pos[0], pos[1], pos[2])) continue;
            auto chunk = at<int32_t>(data, 28);
            auto sub = at<int16_t>(data, 32);
            auto key = (uint64_t(chunk) << 16) | uint16_t(sub);
            // Many floors repeat one image. Retry unloaded art on later sweeps
            // even if the positions have not changed.
            if (!(flags & 32) && !live_art.contains(key) && requested.insert(key).second) {
                try { image_reference(chunk, sub); }
                catch (const Lost &) {}
            }
            append(out, pos);
            append(out, chunk);
            append(out, sub);
            append(out, data[24]); // DF display glyph when the image isn't available
            append(out, uint8_t(std::clamp<int>(at<int16_t>(data, 34), 0, 5)));
            append(out, flags);
            append(out, at<int32_t>(data,0)); // artist_hfid
            memcpy(rows[p].data(),out.data()+out.size()-22,22);
        }
        recent_works.swap(rows);
        if (out != previous_engravings && current() == map) {
            send('E', out);
            previous_engravings = std::move(out);
        }
    }
    void decoration(Bytes &out, Addr imp, int tag) {
        auto mt=get<int16_t>(imp+8);
        auto mi=get<int32_t>(imp+12);
        auto f=fabric(mt,mi);
        int chunk=-1, shape=-1, dye=-1;
        int16_t sub=-1, cloth=-1, dye_q=-1;
        if (tag==0 || tag==1) {
            chunk=get<int32_t>(imp+0x28);
            sub=get<int16_t>(imp+0x2c);
            image_reference(chunk,sub);
        }
        if (tag==1) {
            cloth=get<int16_t>(imp+0x3c);
            dye_q=get<int16_t>(imp+0x4c);
            int index=get<int32_t>(imp+0x58);
            auto dt=get<int16_t>(imp+0x40);
            if (index<0 && dt>=0) index=get<int16_t>(material(dt,get<int32_t>(imp+0x44))+0x4e0);
            dye=rgb(index);
        }
        if (tag==2 || tag==3) shape=get<int32_t>(imp+(tag==2?0x28:0x2c));
        // Complete all fallible reads before appending to the variable-length list.
        auto quality = get<int16_t>(imp+0x18);
        append(out,uint8_t(tag));
        append(out,int8_t(quality));
        append(out,mt);
        append(out,mi);
        append(out,f.color);
        append(out,dye);
        append(out,chunk);
        append(out,sub);
        append(out,int8_t(cloth));
        append(out,int8_t(dye_q));
        append(out,shape);
        put_token(out,f.token);
        put_token(out,f.source);
    }
    void worn(Bytes &out, Addr caste, Addr inv) {
        auto mode = get<int16_t>(inv+8);
        bool held=mode==0 || mode==1;
        if (!held && mode!=2 && mode!=3 && mode!=5 && mode!=10) return;
        auto p = get<Addr>(inv);
        auto kind = type(get<Addr>(p));
        if(held && kind!="item_goblet" && kind!="item_flask" && kind!="item_book" && kind!="item_sheet" &&
           kind!="item_jug" && kind!="item_box" && kind!="item_bucket" && kind!="item_bag" &&
           kind!="item_thread" && kind!="item_cloth")return;
        auto identity=get<int32_t>(p+0x1c);
        bool suit = kind == "item_armor", legs = kind == "item_pants";
        bool limb = kind == "item_shoes" || kind == "item_gloves";
        bool accessory = held || kind=="item_amulet" || kind=="item_earring" || kind=="item_crown" ||
                         kind=="item_ring" || kind=="item_bracelet" || kind=="item_backpack" ||
                         kind=="item_chain" || kind=="item_flask";
        if (!accessory && !suit && !legs && !limb && kind!="item_helm") return;
        auto def = accessory ? Addr(0) : get<Addr>(p+0xe8);
        auto name = accessory ? kind : raw_token(def+8);
        if (name.empty()) return;
        auto part = get<int16_t>(inv+10);
        if(part<0 && !held)return;
        auto body = part<0?Addr(0):entry(caste+0x6c0,part);
        std::string side = body?raw_token(body):"", parent;
        auto connected = body?get<int16_t>(body+0x40):-1;
        if (connected>=0) parent=raw_token(entry(caste+0x6c0,connected));
        auto layer = accessory ? 4 : get<int32_t>(def+(suit ? 0x128 : legs ? 0x138 : 0xf8));
        auto upper = suit ? get<int16_t>(def+0x10e) : limb ? get<int16_t>(def+0xce) : 0;
        auto lower = suit ? get<int16_t>(def+0x110) : legs ? get<int16_t>(def+0x124) : 0;
        auto t = get<int16_t>(p+0xb8);
        auto i = get<int32_t>(p+0xbc);
        auto base_fabric = fabric(t,i);
        int32_t dye = -1, bands = -1, cover = -1;
        int cloth_q = -1, thread_q = -1, dye_q = -1;
        Bytes extras;
        uint16_t count = 0;
        for (auto imp : vector_at(p+0xd0,256)) {
            auto tag = type(get<Addr>(imp));
            int code = tag=="itemimprovement_art_image" ? 0 : tag=="itemimprovement_sewn_image" ? 1 :
                       tag=="itemimprovement_bands" ? 2 : tag=="itemimprovement_covered" ? 3 :
                       tag=="itemimprovement_rings_hanging" ? 4 : tag=="itemimprovement_spikes" ? 5 : -1;
            if (code>=0) {
                try {
                    decoration(extras,imp,code);
                    ++count;
                } catch (const Lost &) {
                    // Keep the item even when an improvement is changing.
                }
            }
            if (tag == "itemimprovement_cloth") cloth_q = get<int16_t>(imp+0x18);
            if (tag == "itemimprovement_thread") thread_q = get<int16_t>(imp+0x18);
            if (tag == "itemimprovement_thread" || tag == "itemimprovement_coloration") {
                // Generated clothes often have a profile but no physical dye material.
                int index = get<int32_t>(imp+0x40);
                auto dt = get<int16_t>(imp+0x28);
                if (index < 0 && dt >= 0)
                    index = get<int16_t>(material(dt,get<int32_t>(imp+0x2c))+0x4e0);
                if (index >= 0) {
                    dye = rgb(index);
                    dye_q = get<int16_t>(imp+0x34);
                }
            }
            if (tag == "itemimprovement_bands" || tag == "itemimprovement_covered") {
                auto trim = fabric(get<int16_t>(imp+8),get<int32_t>(imp+12));
                (tag == "itemimprovement_bands" ? bands : cover) = trim.color;
            }
        }
        // Finish all reads before appending. A disappearing item cannot truncate a row.
        auto id = get<int32_t>(p+0x1c);
        if(identity!=id || get<Addr>(inv)!=p || get<int16_t>(inv+8)!=mode || get<int16_t>(inv+10)!=part)throw Lost{};
        int q = get<int16_t>(p+0xc2), wear = get<int16_t>(p+0xa4);
        append(out,id);
        append(out,t);
        append(out,i);
        append(out,part);
        for (int n : {layer,upper,lower,q,wear,cloth_q,thread_q,dye_q})
            append(out,int8_t(std::clamp(n,-1,127)));
        for (int n : {base_fabric.color,dye,bands,cover}) append(out,n);
        for (const auto *s : {&name,&side,&base_fabric.token,&base_fabric.source}) {
            append(out,uint8_t(s->size()));
            out.insert(out.end(),s->begin(),s->end());
        }
        append(out,uint8_t(mode));
        put_token(out,parent);
        append(out,count);
        out.insert(out.end(),extras.begin(),extras.end());
    }
    // Use the caste's part and modifier tables. Identically named features can
    // have different offsets in different castes (notably hair and whiskers).
    struct Feature {
        int type;
        const char *part;
        const char *noun;
    };
    static constexpr Feature features[] = {
        {3,"LEYE",""},{4,"LEYE",""},{20,"LEYE",""},{6,"LEYE",""},{11,"U_LIP",""},
        {1,"NOSE",""},{2,"NOSE",""},{12,"NOSE",""},{9,"NOSE",""},{13,"L_EAR",""},
        {16,"SKULL",""},{17,"SKULL",""},{18,"SKULL",""},{19,"SKULL",""},
        {1,"HD",""},{0,"HD",""},{2,"HD","eyebrows"},{10,"HD","eyebrows"},
        {5,"HD","eyebrows"},{2,"R_EYELID","eyelashes"},{8,"HD","hair"},
        {10,"HD","hair"},{21,"HD","hair"},{14,"L_EAR",""}
    };
    using FeatureIndices = std::array<size_t,std::size(features)>;
    std::unordered_map<Addr, FeatureIndices> feature_indices;
    const FeatureIndices &layout(Addr caste) {
        if (auto it = feature_indices.find(caste); it != feature_indices.end()) return it->second;
        auto defs = vector_at(caste+0x1620,1024);
        auto idx = values<int32_t>(caste+0x1638);
        auto parts = values<int16_t>(caste+0x1650);
        auto body = vector_at(caste+0x6c0,1024);
        FeatureIndices mapped;
        mapped.fill(size_t(-1));
        for (size_t j=0; j<std::min(idx.size(),parts.size()); ++j) {
            if (size_t(idx[j]) >= defs.size() || size_t(parts[j]) >= body.size()) continue;
            Addr def = defs[idx[j]];
            auto type = get<int16_t>(def);
            auto part = raw_token(body[parts[j]]);
            for (size_t k=0; k<mapped.size(); ++k) {
                auto f = features[k];
                if (type == f.type && part == f.part && (!*f.noun || raw_token(def+0x58) == f.noun))
                    mapped[k] = j;
            }
        }
        return feature_indices.emplace(caste,mapped).first->second;
    }
    // W payload starts with 53 bytes of physical traits, followed by worn items.
    Bytes appearance(Addr p, int race, int16_t caste_id, int8_t sex) {
        auto caste = entry(entry(world+0x11b578,race)+0x178,caste_id);
        auto body = values<int32_t>(p+0x6e8);
        auto mods = values<int32_t>(p+0x700);
        auto sizes = values<int32_t>(caste+0x15d8);
        int size = get<int32_t>(p+0x6ac), base_size = get<int32_t>(p+0x6b0);
        int modifier = get<int32_t>(p+0x718);
        int growth = 100, bulk = 100;
        if (base_size > 0 && modifier > 0 && !sizes.empty() && sizes.back() > 0) {
            growth = int(std::clamp(10000.*base_size/modifier/sizes.back()+.5,1.,100.));
            bulk = int(std::clamp(100.*size/base_size+.5,1.,255.));
        }
        Bytes row;
        append(row,sex);
        auto trait = [&](int n) { append(row,uint8_t(std::clamp(n,0,255))); };
        std::array<int,2> dimensions{100,100};
        auto body_defs = vector_at(caste+0x1608,128);
        for (size_t i=0; i<std::min(body.size(),body_defs.size()); ++i) {
            auto attribute = get<int16_t>(body_defs[i]);
            if (attribute == 0 || attribute == 1) dimensions[attribute] = body[i];
        }
        trait(dimensions[0]);
        trait(dimensions[1]);
        trait(growth);
        trait(bulk);
        auto &indices = layout(caste);
        for (size_t i=0; i<10; ++i) trait(indices[i] < mods.size() ? mods[indices[i]] : 100);
        auto colors = values<int32_t>(p+0x7b8);
        auto groups = vector_at(caste+0x16c8,256);
        std::array<int32_t,3> palette{-1,-1,-1};
        int age = get<int32_t>(world+0x26d4f4) - get<int32_t>(p+0x38c);
        for (size_t i = 0; i < std::min(colors.size(),groups.size()); ++i) {
            auto group = groups[i];
            auto part = raw_token(group+0x70);
            int slot = part == "hair" ? 0 : part == "skin" ? 1 : part == "eyes" ? 2 : -1;
            if (slot < 0) continue;
            auto patterns = values<int32_t>(group);
            if (size_t(colors[i]) >= patterns.size()) continue;
            auto pattern = entry(world+0x125bf8,patterns[colors[i]]);
            auto components = values<int16_t>(pattern+0x20);
            if (components.empty()) continue;
            // Vanilla iris descriptors list sclera, pupil, then iris.
            int col = rgb(components[slot == 2 && components.size() == 3 ? 2 : 0]);
            if (col < 0) continue;
            int from = get<int32_t>(group+0x64), to = get<int32_t>(group+0x68);
            if (from > 0 && to > from && palette[slot] >= 0) {
                double f = std::clamp((age*336.-from)/(to-from),0.,1.);
                int blended = 0;
                for (int shift : {0,8,16}) {
                    int a = (palette[slot] >> shift) & 255, b = (col >> shift) & 255;
                    blended |= int(a+(b-a)*f+.5) << shift;
                }
                col = blended;
            }
            palette[slot] = col;
        }
        append(row,palette);
        auto styles = values<int16_t>(p+0x720);
        auto length_indices = values<int32_t>(caste+0x16b0);
        std::array<int8_t,4> cut{-1,-1,-1,-1};
        std::array<uint16_t,4> length{};
        for (auto s : vector_at(caste+0x16e0,128)) {
            auto token = raw_token(s);
            int k = token == "HAIR" ? 0 : token == "BEARD" ? 1 : token == "MOUSTACHE" ? 2 :
                    token == "SIDEBURNS" ? 3 : -1;
            if (k < 0) continue;
            for (size_t ix : values<int32_t>(s+0x68)) {
                if (ix >= length_indices.size() || size_t(length_indices[ix]) >= mods.size()) continue;
                if (ix < styles.size()) cut[k] = int8_t(styles[ix]);
                length[k] = uint16_t(std::clamp(mods[length_indices[ix]],0,65535));
                break;
            }
        }
        for (int i=0; i<4; ++i) {
            append(row,cut[i]);
            append(row,length[i]);
        }
        for (size_t i=10; i<indices.size(); ++i)
            trait(indices[i] < mods.size() ? mods[indices[i]] : 100);
        // Publish the outfit atomically. units() retains the last complete row on a lost read.
        auto inventory=vector_at(p+0x408,1024);
        for (auto inv : inventory) worn(row,caste,inv);
        if(inventory!=vector_at(p+0x408,1024))throw Lost{};
        return row;
    }

    void units(bool update_looks) {
        if (update_looks) {
            loaded_chunks.clear();
            for (auto chunk : vector_at(world+0x13c70,200000))
                if (chunk) loaded_chunks.emplace(get<int32_t>(chunk),chunk);
        }
        Bytes out, looks;
        std::vector<Addr> addresses;
        decltype(recent_units) pending;
        auto read_tick = get<uint32_t>(world + df::frame);
        std::unordered_map<int32_t,Bytes> visible;
        int16_t race = get<int16_t>(base + df::plot + 0x244c);
        for (auto p : vector_at(world + df::units, 100000)) {
            uint8_t unit[0x134];
            if (!copy(p, unit, sizeof unit)) {
                if(auto it=recent_units.find(p);it!=recent_units.end()){
                    auto id=at<int32_t>(it->second.data(),0);
                    auto pos=at<std::array<int16_t,3>>(it->second.data(),4);
                    if(exposed(pos[0],pos[1],pos[2])) {
                        append(out,it->second);
                        addresses.push_back(p);
                        if(auto prior=profiles.find(id);prior!=profiles.end()){
                            append(looks,id);append(looks,uint32_t(prior->second.size()));
                            looks.insert(looks.end(),prior->second.begin(),prior->second.end());
                            visible.emplace(*prior);
                        }
                    }
                }
                continue;
            }
            auto flags = at<uint32_t>(unit, 0x110);
            // Inactive, left, incoming, ambushing or caged. Tame units remain visible.
            if (flags & (2u | 1u << 8 | 1u << 10 | 1u << 18 | 1u << 21 | 1u << 25))
                continue;
            auto pos = at<std::array<int16_t, 3>>(unit, 0xa8);
            if (!exposed(pos[0], pos[1], pos[2]))
                continue;
            addresses.push_back(p);
            auto id = at<int32_t>(unit, 0x130);
            auto species_id = at<int32_t>(unit,0xa4);
            if (size_t(species_id) < humanoid.size() && (humanoid[species_id] || species_id == race)) {
                auto &row = profiles[id];
                if (update_looks || row.empty()) {
                    try {
                        auto currentLook=appearance(p,species_id,at<int16_t>(unit,0x12c),at<int8_t>(unit,0x12e));
                        if(get<int32_t>(p+0x130)==id && get<int32_t>(p+0xa4)==species_id)
                            row=std::move(currentLook);
                    } catch (const Lost &) {
                        // A changing inventory must not interrupt map and position updates.
                    }
                }
                if (!row.empty()) {
                    append(looks,id);
                    append(looks,uint32_t(row.size()));
                    looks.insert(looks.end(),row.begin(),row.end());
                    visible.emplace(id,std::move(row));
                }
            }
            append(out, id);
            append(out, pos);
            append(out, uint16_t(at<int32_t>(unit, 0xa4) == race ? 1 : 2));
            append(out, at<int16_t>(unit, 0xa0));
            append(out, at<uint16_t>(unit, 0xa4));
        }
        if (current() == map) {
            if (looks != previous_looks) {
                send('W', looks);
                previous_looks = std::move(looks);
            }
            profiles.swap(visible);
            moving_units(out, addresses, read_tick);
            for(size_t i=0;i<addresses.size();i++){
                auto id=at<int32_t>(out.data(),i*sizeof(UnitRow));
                if(auto it=sent_units.find(id);it!=sent_units.end())pending.emplace(addresses[i],it->second);
            }
            recent_units.swap(pending);
        }
    }
    static unsigned item_material_offset(const std::string &name) {
        // Only these concrete classes have a verified mat_type/mat_index
        // pair. Body parts, live specimens, fish etc. have different fields.
        if (name == "item_bar") return 0xba;
        if (name == "item_drink" || name == "item_liquid_misc" ||
            name == "item_plant_growth" || name == "item_powder_misc") return 0xc0;
        static const std::unordered_set<std::string_view> ordinary = {
            "ammo","amulet","animaltrap","anvil","armor","armorstand","backpack","bag",
            "ballistaarrowhead","ballistaparts","barrel","bed","bin","blocks","bolt_thrower_parts",
            "book","boulder","box","bracelet","branch","bucket","cabinet","cage","catapultparts",
            "chain","chair","cheese","cloth","coffin","coin","crown","crutch","door","earring",
            "figurine","flask","floodgate","food","gem","glob","gloves","goblet","grate",
            "hatch_cover","helm","instrument","meat","millstone","orthopedic_cast","pants",
            "pipe_section","plant","quern","quiver","ring","rock","rough","scepter","seeds",
            "sheet","shield","shoes","siegeammo","skin_tanned","slab","smallgem","splint",
            "statue","table","thread","tool","totem","toy","traction_bench","trapcomp",
            "trapparts","weaponrack","weapon","window","wood"
        };
        return ordinary.contains(std::string_view(name).substr(5)) ? 0xb8 : 0;
    }
    void statue(Bytes &out, Addr p, bool building, int32_t id) {
        // building_actual.contained_items holds the installed item. Ignore
        // temporary job materials and any separate decorations on the item.
        Addr item = building ? 0 : p;
        if (building) {
            for (auto slot : vector_at(p+0x128,256)) {
                if (get<int16_t>(slot+8) != 2) continue; // PERM
                auto candidate = get<Addr>(slot);
                if (candidate && type(get<Addr>(candidate)) == "item_statue") {
                    item = candidate;
                    break;
                }
            }
        }
        if (!item) return;
        auto chunk = get<int32_t>(item+0xe8);
        auto sub = get<int16_t>(item+0xec);
        auto quality = get<int16_t>(item+0xc2);
        std::string title;
        try {
            title = short_string(item+0xf8,255);
            image_reference(chunk,sub);
        } catch (const Lost &) {} // Retry unloaded art on the next object scan.
        // Building and item IDs are independent nonnegative counters.
        append(out,building ? id : ~id);
        append(out,chunk);
        append(out,sub);
        append(out,uint8_t(std::clamp<int>(quality,0,5)));
        put_token(out,title);
    }
    void objects() {
        Bytes out, statues;
        Bytes gate_changes, uses, attached;
        Inventory mounts;
        Finishes products;
        decltype(gate_sources) sources;
        decltype(recent_objects) pending;
        auto add=[](Bytes &dst,const Bytes &src){dst.insert(dst.end(),src.begin(),src.end());};
        // Old rows are useful after a partial read only within the current
        // disclosure mask. Filter a copy so a transient miss never widens it.
        auto append_use=[&](const Bytes &row,int z) {
            if(row.empty())return;
            auto ptr=row.data();
            int x0=at<int16_t>(ptr,12),y0=at<int16_t>(ptr,14),width=at<int16_t>(ptr,16),height=at<int16_t>(ptr,18);
            uses.insert(uses.end(),ptr,ptr+20);
            for(int i=0;i<width*height;++i)
                uses.push_back(ptr[20+i] && exposed(x0+i%width,y0+i/width,z)?ptr[20+i]:0);
            auto users=ptr+20+width*height;
            auto count=at<uint16_t>(users,0);
            auto start=uses.size();
            append(uses,uint16_t(0));
            uint16_t visible=0;
            for(int i=0;i<count;++i) {
                auto id=at<int32_t>(users,2+4*i);
                if(!sent_units.contains(id))continue;
                append(uses,id);
                ++visible;
            }
            memcpy(uses.data()+start,&visible,sizeof visible);
        };
        decltype(gates) next_gates;
        for (bool building : {true, false}) {
            auto scan=scanMembers(building);
            for (Addr p : scan.list) {
                auto header=scan.headers.find(p);
                if (header==scan.headers.end()) {
                    auto old=recent_objects.find(p);
                    if(old==recent_objects.end())continue;
                    auto &row=old->second;
                    auto bytes=row.body.data();
                    auto id=at<int32_t>(bytes,0);
                    auto x=at<int16_t>(bytes,4),y=at<int16_t>(bytes,6),z=at<int16_t>(bytes,8);
                    auto x2=at<int16_t>(bytes,10),y2=at<int16_t>(bytes,12);
                    auto cx=(x+x2)/2,cy=(y+y2)/2;
                    auto where=slot(cx/16,cy/16,z);
                    if(auto h=hidden_cache.find(where);h!=hidden_cache.end() && (h->second[cy%16]&(1u<<(cx%16))))continue;
                    if(scan.updated.contains(p) && !exposed(cx,cy,z))continue;
                    if(building==std::string_view((char*)bytes+21,bytes[20]).starts_with("item_"))continue;
                    if(!building && row.parent<0 && mounts.contains(id))continue;
                    if(row.parent>=0) {
                        auto parent=mounts.find(id);
                        if(parent==mounts.end()||parent->second.building!=row.parent)continue;
                        append(attached,id);append(attached,row.parent);
                    }
                    add(out,row.body);add(statues,row.statue);append_use(row.use,z);
                    mounts.insert(row.mounted.begin(),row.mounted.end());
                    if(building && gates.contains(id)) {
                        next_gates[id]=gates.at(id);
                        if(gate_sources.contains(id))sources[id]=gate_sources.at(id);
                    }
                    auto host=uint32_t(id)|(uint64_t(!building)<<32);
                    if(auto f=finishes.find(host);f!=finishes.end())products.emplace(*f);
                    pending.emplace(*old);
                    continue;
                }
                auto buf=header->second.data();
                int x, y, z, x2, y2, id;
                int16_t material = -1, stage = 1, sub = -1;
                if (building) {
                    x = at<int>(buf, 8);
                    y = at<int>(buf, 12);
                    z = at<int>(buf, 32);
                    x2 = at<int>(buf, 20);
                    y2 = at<int>(buf, 24);
                    id = at<int>(buf, 0x50);
                    if (x > x2 || y > y2 || !map.inside(x, y, z) || !map.inside(x2, y2, z))
                        continue;
                    stage = at<int16_t>(buf, 0x120);
                } else {
                    id = at<int>(buf, 28);
                    auto mounted = mounts.find(id);
                    if (mounted != mounts.end()) {
                        if (at<uint32_t>(buf, 16) & (16u | 1024u | 2048u | (1u << 17) | (1u << 24)))
                            continue;
                        auto m = mounted->second;
                        x = x2 = m.x;
                        y = y2 = m.y;
                        z = m.z;
                        sub = -2;
                        append(attached, id);
                        append(attached, m.building);
                    } else {
                    if ((at<uint32_t>(buf, 16) &
                         (1 | 8 | 16 | 32 | 1024 | 2048 | (1 << 17) | (1 << 24))) != 1)
                        continue;
                    x = x2 = at<int16_t>(buf, 8);
                    y = y2 = at<int16_t>(buf, 10);
                    z = at<int16_t>(buf, 12);
                    id = at<int>(buf, 28);
                    }
                }
                if (!exposed((x + x2) / 2, (y + y2) / 2, z))
                    continue;
                std::string name;
                try {name=type(at<Addr>(buf,0));} catch(const Lost &){continue;}
                if (!name.starts_with(building ? "building_" : "item_"))
                    continue;
                if (name == "building_workshop")
                    sub = at<int16_t>(buf, 0x148);
                auto &row=pending[p];
                row.vptr=at<Addr>(buf,0);row.building=building;row.refreshed=transport::sequence;
                auto old=recent_objects.find(p);
                const ObjectRow *prior=old!=recent_objects.end()&&old->second.vptr==row.vptr&&at<int32_t>(old->second.body.data(),0)==id?&old->second:nullptr;
                if(building) {
                    try {
                        building_use(row.use,row.mounted,name,p,buf,id,sub);
                    }catch(const Lost &) {
                        row.mounted.clear();row.use.clear();
                        if(prior) {
                            row.use=prior->use;
                            row.mounted=prior->mounted;
                            sub=at<int16_t>(prior->body.data(),18);
                        }
                    }
                    append_use(row.use,z);
                    mounts.insert(row.mounted.begin(),row.mounted.end());
                }else if(sub==-2)row.parent=mounts.at(id).building;
                auto begin=out.size(),art_begin=statues.size();
                if (building && actuated(name)) {
                    bool bridge=name=="building_bridge";
                    sub=gate_state(buf,bridge);
                    sources[id]={p,at<Addr>(buf,0),x,y,z,bridge};
                    next_gates[id]=sub;
                    if(!gates.contains(id)||gates.at(id)!=sub){
                        append(gate_changes,id);
                        for(int a:{x,y,z,int(sub)})append(gate_changes,int16_t(a));
                    }
                    // State travels separately from the immutable building body.
                    sub=-1;
                }
                if (name == "building_statue" || name == "item_statue") {
                    try { statue(statues,p,building,id); }
                    catch (const Lost &) {
                        if(prior)add(statues,prior->statue);
                    }
                }
                uint16_t finish = 0;
                unsigned offset = building ? 0x28 : item_material_offset(name);
                if (offset && (building || copy(p+offset,buf+offset,8))) {
                    material = at<int16_t>(buf,offset);
                    finish = finish_id(material,at<int32_t>(buf,(offset+4)&~3u));
                }
                else if(offset && prior) {
                    material=at<int16_t>(prior->body.data(),14);
                    finish=at<uint16_t>(prior->body.data(),prior->body.size()-2);
                }
                auto host=uint32_t(id)|(uint64_t(!building)<<32);
                if(prior && transport::sequence-prior->refreshed<12 && prior->parent==row.parent &&
                   at<int16_t>(prior->body.data(),4)==x && at<int16_t>(prior->body.data(),6)==y &&
                   at<int16_t>(prior->body.data(),8)==z && finishes.contains(host)) {
                    products.emplace(host,finishes.at(host));
                    row.refreshed=prior->refreshed;
                } else finished_goods(products,building,p,name,id,x,y,z,finish);
                append(out, id);
                for (int n : {x, y, z, x2, y2, int(material), int(stage), int(sub)})
                    append(out, int16_t(n));
                append(out, uint8_t(name.size()));
                out.insert(out.end(), name.begin(), name.end());
                append(out,finish);
                row.body.assign(out.begin()+begin,out.end());
                row.statue.assign(statues.begin()+art_begin,statues.end());
            }
        }
        if(current()!=map)return;
        recent_objects.swap(pending);
        append(uses,int32_t(-1));
        uses.insert(uses.end(),attached.begin(),attached.end());
        if(uses!=previous_use) {
            transport::enqueue('Y',uses,wire::Replace);
            previous_use=std::move(uses);
        }
        if ((out != previous_objects || statues != previous_statues || first_objects) && current() == map) {
            if (statues != previous_statues) {
                send('F',statues);
                previous_statues = std::move(statues);
            }
            changed_objects(out, first_objects);
            first_objects = false;
            previous_objects = std::move(out);
        }
        if (!gate_changes.empty()) transport::enqueue('K',gate_changes);
        gates.swap(next_gates);
        gate_sources.swap(sources);
        send_finishes(std::move(products));
    }
    void run() {
        if (!accessible()) {
            status("系统拒绝只读访问游戏进程");
            std::this_thread::sleep_for(2s);
            return;
        }
        auto pe = get<uint32_t>(base + 60);
        if (get<uint16_t>(base) != 0x5a4d || pe > 4096 || get<uint32_t>(base + pe + 8) != 0x6aea05a1 ||
            get<uint32_t>(base + pe + 80) != 0x2734000 || !matches_image(target.path)) {
            status("游戏映像与本机已核对的内存布局不符");
            std::this_thread::sleep_for(3s);
            return;
        }
        unsigned tick = 0;
        while (true) {
            auto next = Clock::now() + 100ms;
            auto m = current();
            if (!m.index) {
                status("已连接游戏，等待要塞模式地图");
                map = {};
                std::this_thread::sleep_for(700ms);
                continue;
            }
            bool fresh = map != m;
            transport::begin(fresh,get<uint32_t>(world+df::frame));
            if (fresh) {
                reset(m);
                tick = 0;
            } else
                header(false);
            bool slow=tick%5==0||tick%5==2;
            if(slow){
                terrain(tick%10==0);
                try {fires();} catch(const Lost&){transport::enqueue('Z',{},wire::Unavailable);}
            }
            units(tick%10==0);
            if(tick%10==0) floor_engravings();
            refresh_gates();
            if(slow) objects();
            transport::end.lastTick=get<uint32_t>(world+df::frame);
            if(current()!=map)throw Lost{};
            transport::flush();
            tick++;
            std::this_thread::sleep_until(next);
        }
    }
};
int main() {
#ifdef _WIN32
    // Text mode would insert CR bytes before every 0x0a, including length fields.
    if (_setmode(_fileno(stdout), _O_BINARY) == -1)
        return 1;
#else
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    if (getppid() == 1)
        return 0;
#endif
    while (true) {
        try {
            auto t = find_game();
            if (t.pid)
                Reader(t).run();
            else
                status("等待矮人要塞进程");
        } catch (const Lost &) {
            status("地图正在切换，重新读取");
        } catch (const std::exception &) {
            status("无法读取游戏目录，正在重试");
        }
        std::this_thread::sleep_for(800ms);
    }
}
