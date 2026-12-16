// Box differences are six non-overlapping slabs. The rotating cursor
// survives motion, including small movements across 16-tile boundaries.
struct BlockBox {
    int lo[3]{}, hi[3]{};
    template <class F> void difference(BlockBox other, F fn) const {
        auto core = *this;
        for (int axis = 0; axis < 3; ++axis) {
            auto emit = [&](int begin, int end) {
                auto b = core;
                b.lo[axis] = begin;
                b.hi[axis] = end;
                for (int z = b.lo[2]; z < b.hi[2]; ++z)
                    for (int y = b.lo[1]; y < b.hi[1]; ++y)
                        for (int x = b.lo[0]; x < b.hi[0]; ++x)
                            fn(x, y, z);
            };
            int low = std::clamp(other.lo[axis], core.lo[axis], core.hi[axis]);
            int high = std::clamp(other.hi[axis], low, core.hi[axis]);
            emit(core.lo[axis], low);
            emit(high, core.hi[axis]);
            if (low == high)
                break;
            core.lo[axis] = low;
            core.hi[axis] = high;
        }
    }
};
struct Window {
    BlockBox box;
    std::vector<int> ids;
    std::vector<int> unseen;
    std::unordered_map<int, size_t> index;
    size_t cursor = 0, near_cursor = 0;
};
std::array<Window, 4> windows;
size_t far_cursor = 0;
std::unordered_map<int, uint64_t> revisions;
std::vector<uint64_t> selected_blocks;
struct Survey {
    // A column is not a height map. Keep every air interval under its
    // topmost revealed surface; absent and unread locations stay distinct.
    enum State : uint8_t { Unread, Absent, Sealed, Air, Exposed };
    struct Span {int first,last;State kind;};
    std::vector<State> levels;
    std::vector<Span> intervals;
    int highest=-1,next=-1;
    bool dirty=true;
    void note(int z,State state) {
        if (levels[z]==state) return;
        levels[z]=state; dirty=true;
    }
    void rebuild() {
        if (!dirty) return;
        dirty=false; intervals.clear();highest=next=-1;
        for (int z=int(levels.size())-1;z>=0;--z) {
            State s=levels[z];
            if (s==Exposed&&highest<0) highest=z;
            if (s==Unread&&next<0) next=z;
            if (!intervals.empty()&&intervals.back().kind==s) intervals.back().first=z;
            else intervals.push_back({z,z,s});
        }
    }
};
std::vector<Survey> surveys;
size_t survey_cursor=0;
void survey_grid() {
    if (surveys.empty()) {
        surveys.resize(count_x*count_y);
        for (auto &column:surveys) column.levels.resize(map.z);
    }
    for (size_t id=0;id<pointers.size();++id) {
        auto &column=surveys[id%surveys.size()];
        int z=int(id/surveys.size());
        if (!pointers[id]) column.note(z,Survey::Absent);
        else if (column.levels[z]==Survey::Absent) column.note(z,Survey::Unread);
    }
}
void observe(int id,const SceneBlock &b,const HiddenRows &hidden) {
    auto &column=surveys[id%surveys.size()];
    auto state=Survey::Sealed;
    for (int j=0;j<256;++j) {
        if ((hidden[j>>4]>>(j&15))&1) continue;
        state=Survey::Air;
        if ((b.cells[j]&65535u)&&(b.cells[j]&(1u<<20))) {state=Survey::Exposed;break;}
    }
    column.note(int(id/surveys.size()),state);
}
std::vector<int> select_blocks() {
    const auto &req = transport::areas;
    auto f = req.areas[0];
    if (!transport::active(f)) {
        auto [x, y, z] = camera();
        f = {x, y, z, 32, 3, 3};
    }
    f.x = std::clamp(f.x, 0, map.x - 1);
    f.y = std::clamp(f.y, 0, map.y - 1);
    f.z = std::clamp(f.z, 0, map.z - 1);
    f.radius = std::clamp<int>(f.radius, 16, 512);
    f.above = std::min<int>(f.above, map.z - 1 - f.z);
    f.below = std::min<int>(f.below, f.z);
    const bool full_height = f.above + f.below + 1 == map.z;
    transport::end.coverage = f;
    if (transport::active(req.areas[0]))
        transport::end.requestGeneration = req.generation;
    selected_blocks.resize((pointers.size() + 63) / 64);
    std::vector<int> result;
    auto add = [&](int id) {
        auto &word = selected_blocks[id / 64];
        uint64_t bit = uint64_t(1) << (id % 64);
        if (!(word & bit))
            result.push_back(id);
        word |= bit;
    };
    for (int id : retry)
        add(id);
    retry.clear();
    for (int i = 0; i < 4; ++i) {
        auto &w = windows[i];
        auto a = req.areas[i];
        bool enabled = !i || (i < req.count && transport::active(a));
        BlockBox next;
        int quota = 0;
        if (enabled) {
            int x = i ? std::clamp(a.x, 0, map.x - 1) : f.x;
            int y = i ? std::clamp(a.y, 0, map.y - 1) : f.y;
            int z = i ? std::clamp(a.z, 0, map.z - 1) : f.z;
            int r = i ? std::min<int>(a.radius, 512) : f.radius;
            next = {{std::max(0, x - r) / 16, std::max(0, y - r) / 16,
                     std::max(0, z - (i ? a.below : f.below))},
                    {std::min(map.x - 1, x + r) / 16 + 1, std::min(map.y - 1, y + r) / 16 + 1,
                     std::min(map.z, z + (i ? a.above : f.above) + 1)}};
            quota = i ? (a.category == wire::Tracked ? 40 : 28) : 160;
            for (int k = std::max(0, z - 1); k <= std::min(map.z - 1, z + 1); ++k)
                for (int j = std::max(0, y / 16 - 1); j <= std::min(count_y - 1, y / 16 + 1); ++j)
                    for (int l = std::max(0, x / 16 - 1); l <= std::min(count_x - 1, x / 16 + 1); ++l)
                        add(slot(l, j, k));
            // Keep local edits responsive while the main cursor spans the entire tower.
            if (!i && full_height) {
                // Each sweep reserves both an unread interval and the known
                // skyline. The independent age cursor below also visits deep
                // sealed spans and underpasses regardless of roof coverage.
                int nx=next.hi[0]-next.lo[0],ny=next.hi[1]-next.lo[1];
                for (int j=0;j<std::min(16,nx*ny);++j) {
                    int at=survey_cursor++%(nx*ny);
                    int bx=next.lo[0]+at%nx,by=next.lo[1]+at/nx;
                    auto &column=surveys[by*count_x+bx];
                    column.rebuild();
                    if (column.next>=0) add(slot(bx,by,column.next));
                    if (column.highest>=0) add(slot(bx,by,column.highest));
                    for (auto &span:column.intervals) if (span.kind==Survey::Air && span.first<=z+2 && span.last>=z-2) {
                        add(slot(bx,by,std::clamp(z,span.first,span.last)));
                        break;
                    }
                }
                constexpr int local = 40;
                quota -= local;
                for (int n = 0; n < local; ++n) {
                    int at = w.near_cursor++ % (5 * 5 * 11);
                    int bx = x / 16 + at % 5 - 2, by = y / 16 + at / 5 % 5 - 2, bz = z + at / 25 - 5;
                    if (bx >= 0 && bx < count_x && by >= 0 && by < count_y && bz >= 0 && bz < map.z)
                        add(slot(bx, by, bz));
                }
            }
        }
        w.box.difference(next, [&](int x, int y, int z) {
            int id = slot(x, y, z), last = w.ids.back();
            auto at = w.index.at(id);
            w.ids[at] = last;
            w.index[last] = at;
            w.ids.pop_back();
            w.index.erase(id);
        });
        auto start=w.unseen.size();
        next.difference(w.box, [&](int x, int y, int z) {
            int id = slot(x, y, z);
            w.index[id] = w.ids.size();
            w.ids.push_back(id);
            if (!i && pointers[id] && !revisions.contains(id)) w.unseen.push_back(id);
        });
        w.box = next;
        if (w.unseen.size()!=start) {
            // Fill a complete neighbourhood before going to the next ring.
            // On a hillside the next roof can be several levels above the eye.
            std::erase_if(w.unseen,[&](int id){return !w.index.contains(id);});
            auto rank=[&](int id) {
                int dz=id/(count_x*count_y)-f.z;
                int dx=std::max(0,std::abs(16*(id%count_x)+8-f.x)-8);
                int dy=std::max(0,std::abs(16*(id/count_x%count_y)+8-f.y)-8);
                int d2=dx*dx+dy*dy+dz*dz;
                // A roof directly overhead is as urgent as ground the same distance ahead.
                int ring=d2<64 ? 0 : d2<1024 ? 1 : d2<4096 ? 2 : 3;
                return std::tuple{ring,full_height?0:std::abs(dz),d2,id};
            };
            std::sort(w.unseen.begin(),w.unseen.end(),[&](int a,int b){return rank(a)>rank(b);});
            w.unseen.erase(std::unique(w.unseen.begin(),w.unseen.end()),w.unseen.end());
        }
        while (!w.unseen.empty() && result.size()<400) {
            int id=w.unseen.back();
            w.unseen.pop_back();
            if (w.index.contains(id) && pointers[id] && !revisions.contains(id)) add(id);
        }
        for (size_t j = 0; j < std::min<size_t>(quota, w.ids.size()); ++j)
            add(w.ids[w.cursor++ % w.ids.size()]);
    }
    size_t remaining = result.size() < 600 ? 640 - result.size() : 40;
    for (size_t j = 0; j < std::min(order.size(), remaining); ++j)
        add(order[far_cursor++ % order.size()]);
    for (int id : result)
        selected_blocks[id / 64] = 0;
    return result;
}
// Absolute quantities, including the first empty observation. Unavailable
// never withdraws the last complete observation or advances its clock.
struct AirReading {
    std::vector<wire::Flow> rows;
    wire::Mode mode = wire::Patch;
};
std::unordered_map<int, AirReading> airReadings;
void air(int id, Addr ptr, const HiddenRows &hidden, uint32_t tick) {
    using namespace wire;
    auto &prior = airReadings[id];
    AirBlock key{uint16_t(id % count_x),uint16_t(id / count_x % count_y),uint16_t(id / count_x / count_y),tick};
    std::vector<Flow> rows;
    Mode mode = Replace;
    try {
        if (!ptr) throw Lost{};
        auto before = get<std::array<Addr,3>>(ptr + 0x68);
        auto [first,last,cap] = before;
        if (last < first || cap < last || (last-first)%sizeof(Addr) || last-first > 16384*sizeof(Addr))
            throw Lost{};
        std::vector<Addr> pointers((last-first)/sizeof(Addr));
        if (last!=first && !copy(first,pointers.data(),last-first)) throw Lost{};
        for (auto a : pointers) {
            if (!a) continue;
            auto data = get<std::array<uint8_t,24>>(a);
            if (data[0x17]&1) continue;
            Flow row{};
            memcpy(&row,data.data(),16);
            if (row.type!=Mist && row.type!=MaterialDust && row.type!=Smoke &&
                row.type!=Gas && row.type!=Vapor) continue;
            if (row.intensity<=0 || row.x<0 || row.y<0 || row.x/16!=key.x || row.y/16!=key.y ||
                row.z!=key.z || (hidden[row.y&15] & (1u<<(row.x&15)))) continue;
            if (!copy(a+0x17, &data[0x17],1) || (data[0x17]&1)) throw Lost{};
            row.intensity = std::min<int>(100,row.intensity);
            rows.push_back(row);
        }
        if (before != get<std::array<Addr,3>>(ptr+0x68)) throw Lost{};
        auto identity=[](Flow r) {return std::tuple{r.y,r.x,r.type,r.materialType,r.materialIndex};};
        std::sort(rows.begin(),rows.end(),[&](Flow a, Flow b){return identity(a)<identity(b);});
        size_t n=0;
        for (auto row : rows) {
            if (n && identity(rows[n-1])==identity(row))
                rows[n-1].intensity=std::min(100,rows[n-1].intensity+row.intensity);
            else {
                row.material=finish_id(row.materialType,row.materialIndex);
                rows[n++]=row;
            }
        }
        rows.resize(n);
    } catch (const Lost &) {
        mode = Unavailable;
        rows.clear();
    }
    if (mode == prior.mode && rows == prior.rows) return;
    if (!new_materials.empty()) {send('M',new_materials); new_materials.clear();}
    Bytes out;
    append(out,key);
    for (auto &row : rows) append(out,row);
    transport::enqueue('A',out,mode);
    prior={std::move(rows),mode};
}
bool delta(int id, const SceneBlock &b, const HiddenRows &hidden, const BlockData *raw, Addr ptr,
           uint32_t tick) {
    using namespace transport;
    auto old = cache.find(id);
    auto mask = hidden_cache.find(id);
    Page p{uint16_t(id % count_x),
           uint16_t(id / count_x % count_y),
           uint16_t(id / count_x / count_y),
           {},
           hidden};
    bool fresh = !revisions.contains(id);
    HiddenRows before = mask == hidden_cache.end() ? HiddenRows{} : mask->second;
    const static SceneBlock empty{};
    const auto &previous = old == cache.end() ? empty : old->second;
    if (!fresh && previous == b && before == hidden)
        return true;
    if (raw && tick != get<uint32_t>(world + df::frame)) {
        BlockData now;
        if (!copy(ptr + 0xa0, &now, sizeof now) || memcmp(&now, raw, sizeof now)) {
            Bytes body;
            append(body, p);
            enqueue('D', body, Unavailable);
            if (retry.size() < 128)
                retry.push_back(id);
            return false;
        }
    }
    observe(id,b,hidden);
    Bytes changed;
    for (int i = 0; i < 256; ++i) {
        auto bit = uint16_t(1u << (i % 16));
        if (!fresh && previous.cells[i] == b.cells[i] && previous.plants[i] == b.plants[i] &&
            previous.materials[i] == b.materials[i] && !((before[i / 16] ^ hidden[i / 16]) & bit))
            continue;
        p.dirty[i / 16] |= bit;
        if (!(hidden[i / 16] & bit)) {
            append(changed, b.cells[i]);
            append(changed, b.materials[i]);
            if ((b.cells[i] >> 22) >= 16)
                append(changed, b.plants[i]);
        }
    }
    Bytes body;
    append(body, p);
    body.insert(body.end(), changed.begin(), changed.end());
    if (hidden == HiddenRows{})
        hidden_cache.erase(id);
    else
        hidden_cache[id] = hidden;
    if (b == empty)
        cache.erase(id);
    else
        cache[id] = b;
    if (!new_materials.empty()) {
        send('M', new_materials);
        new_materials.clear();
    }
    enqueue('D', body, fresh ? Replace : Patch, ++revisions[id]);
    end.blocks++;
    return true;
}
Bytes previous_fires;
void fires() {
    Bytes flames;
    for (auto p : vector_at(world + df::fires, 2000000)) {
        auto pos = get<std::array<int16_t, 3>>(p);
        if (exposed(pos[0], pos[1], pos[2]))
            append(flames, pos);
    }
    if (flames != previous_fires) {
        send('Z', flames);
        previous_fires = std::move(flames);
    }
}
using UnitRow = std::array<uint8_t, 16>;
std::unordered_map<int32_t, UnitRow> sent_units;
std::unordered_map<int32_t, int16_t> gates;
std::vector<int> retry;
bool full_units = true;
void moving_units(const Bytes &data, const std::vector<Addr> &addresses, uint32_t tick) {
    bool crossed = tick != get<uint32_t>(world + df::frame);
    decltype(sent_units) next;
    Bytes patch, removed;
    for (size_t i = 0; i < data.size(); i += sizeof(UnitRow)) {
        auto id = at<int32_t>(data.data(), i);
        auto row = at<UnitRow>(data.data(), i);
        auto old = sent_units.find(id);
        if (old == sent_units.end() || old->second != row) {
            if (crossed) {
                std::array<int16_t, 3> now;
                auto p = addresses[i / sizeof(UnitRow)];
                if (!copy(p + 0xa8, &now, sizeof now) || memcmp(&now, row.data() + 4, sizeof now) ||
                    !exposed(now[0], now[1], now[2])) {
                    // A later scan will retry this ID independently. A stale row
                    // may survive only while its old cell is still revealed.
                    if (old != sent_units.end()) {
                        auto a = at<std::array<int16_t, 3>>(old->second.data(), 4);
                        if (exposed(a[0], a[1], a[2]))
                            next.emplace(id, old->second);
                    }
                    continue;
                }
            }
            append(patch, row);
        }
        next.emplace(id, row);
    }
    if (full_units || next.empty()) {
        if (full_units || !sent_units.empty())
            send('U', patch);
        full_units = false;
    } else {
        for (auto &[id, row] : sent_units)
            if (!next.contains(id))
                append(removed, id);
        if (!removed.empty())
            transport::enqueue('u', removed, wire::Erase);
        if (!patch.empty())
            transport::enqueue('U', patch, wire::Patch);
    }
    sent_units.swap(next);
}

// A partial replacement removes the old footprint before inserting the new
// row. IDs of items and buildings belong to different DF namespaces.
void changed_objects(const Bytes &next, bool first) {
    if (!new_materials.empty()) {
        send('M', new_materials);
        new_materials.clear();
    }
    if (first || next.empty()) {
        send('B', next);
        return;
    }
    using Rows = std::unordered_map<uint64_t, size_t>;
    auto length = [](const Bytes &b, size_t at) { return 23 + b[at + 20]; };
    auto key = [](const Bytes &b, size_t i) {
        bool item = std::string_view(reinterpret_cast<const char *>(b.data() + i + 21), b[i + 20])
                        .starts_with("item_");
        return (uint64_t(item) << 32) | at<uint32_t>(b.data(), i);
    };
    Rows old;
    for (size_t i = 0; i < previous_objects.size(); i += length(previous_objects, i))
        old.emplace(key(previous_objects, i), i);
    Bytes upserts, removals;
    for (size_t i = 0; i < next.size(); i += length(next, i)) {
        auto k = key(next, i);
        auto it = old.find(k);
        auto n = length(next, i);
        if (it != old.end() && length(previous_objects, it->second) == n &&
            !memcmp(next.data() + i, previous_objects.data() + it->second, n)) {
            old.erase(it);
            continue;
        }
        upserts.insert(upserts.end(), next.begin() + i, next.begin() + i + n);
    }
    for (auto [k, i] : old) {
        append(removals, uint8_t(k >> 32));
        removals.insert(removals.end(), previous_objects.begin() + i, previous_objects.begin() + i + 14);
    }
    if (removals.size() + upserts.size() >= next.size())
        send('B', next);
    else {
        if (!removals.empty())
            transport::enqueue('b', removals, wire::Erase);
        if (!upserts.empty())
            transport::enqueue('B', upserts, wire::Patch);
    }
}

struct Mount {
    int32_t building;
    int16_t x, y, z;
};
using Inventory = std::unordered_map<int32_t, Mount>;
Bytes previous_use;
void building_use(Bytes &uses, Inventory &mounts, const std::string &name, Addr p, const uint8_t *data,
                  int32_t id, int16_t &subtype) {
    auto cx = at<int32_t>(data, 16), cy = at<int32_t>(data, 28), z = at<int32_t>(data, 32);
    if (!exposed(cx, cy, z))
        return;
    bool zone = name == "building_civzone", stockpile = name == "building_stockpile";
    bool display = name == "building_display_furniture";
    bool workshop = name == "building_workshop", furnace = name == "building_furnace";
    bool shelf = name == "building_bookcase", table = name == "building_table";
    bool bed = name == "building_bed", seat = name == "building_chair";
    if (!zone && !stockpile && !display && !shelf && !table && !furnace && !workshop && !bed && !seat)
        return;
    if (furnace)
        subtype = get<int16_t>(p + df::furnace_kind);
    if (zone)
        subtype = int16_t(get<int32_t>(p + df::zone_kind));
    std::vector<int32_t> users, items;
    if (zone) {
        users = values<int32_t>(p + df::zone_users, 65535);
        std::erase_if(users, [this](int id) { return !sent_units.contains(id); });
    }
    if (bed || seat) {
        auto occupants = values<int32_t>(p + df::furniture_users, 256);
        auto modes = values<int16_t>(p + df::furniture_modes, 256);
        if (occupants.size() != modes.size()) throw Lost{};
        for (size_t i = 0; i < modes.size(); ++i) {
            // Sleep, rest and surgery place the patient on the mattress.
            // A carry reservation or a table assignment alone does not.
            auto mode = modes[i];
            if (bed ? (mode!=2 && mode!=3 && mode!=5) : (mode!=0 && mode!=7 && mode!=8)) continue;
            auto it = sent_units.find(occupants[i]);
            if (it == sent_units.end()) continue;
            const auto *unit = it->second.data();
            if (at<int16_t>(unit,4)==cx && at<int16_t>(unit,6)==cy && at<int16_t>(unit,8)==z)
                users.push_back(it->first);
        }
    }
    if (display)
        items = values<int32_t>(p + df::display_items, 65535);
    if (shelf || table || workshop || furnace) {
        for (auto ref : vector_at(p + df::contents, 65535)) {
            // Only TEMP is a visible object. PERM is part of the structure.
            if (!ref || get<int16_t>(ref + 8) != 0)
                continue;
            auto item = get<Addr>(ref);
            if (item && !(get<uint32_t>(item + 16) & (16u | (1u << 24))))
                items.push_back(get<int32_t>(item + 28));
        }
    }
    for (auto item : items)
        mounts[item] = {id, int16_t(cx), int16_t(cy), int16_t(z)};
    Bytes mask;
    auto x = at<int32_t>(data, 0x38), y = at<int32_t>(data, 0x3c);
    auto width = at<int32_t>(data, 0x40), height = at<int32_t>(data, 0x44);
    auto cells = at<Addr>(data, 0x30);
    if ((zone || stockpile) && cells && width > 0 && width <= map.x && height > 0 && height <= map.y &&
        x >= 0 && y >= 0 && x <= map.x - width && y <= map.y - height) {
        mask.resize(size_t(width) * height);
        if (!copy(cells, mask.data(), mask.size()))
            throw Lost{};
        for (size_t i = 0; i < mask.size(); ++i)
            if (mask[i] && !exposed(x + i % width, y + i / width, z))
                mask[i] = 0;
    } else
        x = y = width = height = 0;
    auto a = at<Addr>(data, 0x58), b = at<Addr>(data, 0x60);
    int jobs = b >= a && (b - a) % 8 == 0 && (b - a) / 8 < 32768 ? int((b - a) / 8) : -1;
    append(uses, id);
    for (auto v : {cx, cy, z, jobs, x, y, width, height})
        append(uses, int16_t(v));
    uses.insert(uses.end(), mask.begin(), mask.end());
    append(uses, uint16_t(users.size()));
    for (auto user : users)
        append(uses, user);
}

// Only these item classes share the observed crafted-item layout.
// Transport tags are independent of both DF enums and the clothing stream.
using Finishes = std::unordered_map<uint64_t, Bytes>;
Finishes finishes;
std::unordered_set<uint64_t> missingFinishes;
// Cache only rows admitted by the last revealed scan. Membership in the new
// source vector is required even for fallback, so a deletion is definitive.
std::unordered_map<Addr, UnitRow> recent_units;
std::unordered_map<Addr, std::array<uint8_t, 22>> recent_works;
struct ObjectRow {
    Bytes body, statue, use;
    Inventory mounted;
    int32_t parent = -1;
    Addr vptr = 0;
    bool building = false;
    uint64_t refreshed = 0;
};
std::unordered_map<Addr, ObjectRow> recent_objects;
struct MemberCursor {
    Addr begin = 0, end = 0, cursor = 0;
    std::unordered_set<Addr> seen;
    unsigned rotation = 0;
};
std::array<MemberCursor, 2> members;
using HeaderBytes = std::array<uint8_t, 0x14c>;
struct Scan {
    std::vector<Addr> list;
    std::unordered_map<Addr, HeaderBytes> headers;
    std::unordered_set<Addr> updated;
};
Scan scanMembers(bool building) {
    auto &m = members[building];
    Addr location = world + (building ? df::buildings : df::items);
    Scan scan;
    bool complete = false;
    try {
        auto [begin, end, cap] = get<std::array<Addr, 3>>(location);
        if (end < begin || cap < end || (end - begin) % 8 || end - begin > 16000000)
            throw Lost{};
        if (!m.cursor || m.begin != begin || m.end > end) {
            m.begin = begin;
            m.cursor = begin;
            m.end = end;
            m.seen.clear();
        }
        Addr last = std::min(m.end, m.cursor + 8 * (building ? 768 : 3072));
        std::vector<Addr> batch((last - m.cursor) / 8);
        if (!batch.empty() && !copy(m.cursor, batch.data(), batch.size() * 8))
            throw Lost{};
        auto after = get<std::array<Addr, 2>>(location);
        if (after[0] != begin || after[1] < m.end) {
            m.cursor = 0;
            throw Lost{};
        }
        for (auto a : batch)
            if (a && m.seen.insert(a).second)
                scan.updated.insert(a);
        m.cursor = last;
        complete = last == m.end;
    } catch (const Lost &) { /* Keep the directory. No deletion on an incomplete pass. */
    }
    ++m.rotation;
    unsigned hot = 0;
    for (auto &[p, row] : recent_objects) {
        if (row.building != building || (complete && !m.seen.contains(p)))
            continue;
        auto data = row.body.data();
        int x = at<int16_t>(data, 4), y = at<int16_t>(data, 6), z = at<int16_t>(data, 8);
        bool active = row.parent >= 0;
        for (auto &a : transport::areas.areas)
            if (transport::active(a) && abs(x - a.x) <= a.radius && abs(y - a.y) <= a.radius &&
                z >= a.z - a.below && z <= a.z + a.above)
                active = true;
        if (active && (at<uint32_t>(data, 0) + m.rotation) % 4 == 0 && hot < 384) {
            scan.updated.insert(p);
            ++hot;
        }
        if (!scan.updated.contains(p))
            scan.list.push_back(p);
    }
    if (complete) {
        m.cursor = 0;
        m.seen.clear();
    }
    std::vector<Addr> addresses(scan.updated.begin(), scan.updated.end());
    std::sort(addresses.begin(), addresses.end());
    const size_t length = building ? sizeof(HeaderBytes) : 32;
    std::array<uint8_t, 4096> merged;
    for (size_t i = 0; i < addresses.size();) {
        auto start = addresses[i];
        size_t j = i + 1;
        while (j < addresses.size() && (addresses[j] + length - 1) / 4096 == start / 4096 &&
               addresses[j] - start + length <= merged.size())
            ++j;
        if (copy(start, merged.data(), addresses[j - 1] - start + length)) {
            for (size_t k = i; k < j; ++k)
                memcpy(scan.headers[addresses[k]].data(), merged.data() + addresses[k] - start, length);
        } else
            for (size_t k = i; k < j; ++k)
                if (!copy(addresses[k], scan.headers[addresses[k]].data(), length))
                    scan.headers.erase(addresses[k]);
        i = j;
    }
    scan.list.insert(scan.list.end(), addresses.begin(), addresses.end());
    std::sort(scan.list.begin(), scan.list.end());
    return scan;
}
struct GateSource {
    Addr address, vptr;
    int x, y, z;
    bool bridge;
};
bool actuated(std::string_view name) {
    return name=="building_door" || name=="building_hatch" || name=="building_bridge" ||
           name=="building_floodgate" || name=="building_grate_wall" || name=="building_grate_floor" ||
           name=="building_bars_vertical" || name=="building_bars_floor";
}
// Doors and hatches carry door_flags. Bridge and panel gate_flags use
// the low byte. The bridge's signed anchor follows its timer in DF.
int16_t gate_state(const uint8_t *record,bool bridge) {
    if (!bridge) return at<int16_t>(record,0x148);
    int anchor=at<int8_t>(record,0x14b);
    return int16_t(record[0x148]|((anchor>=0 && anchor<=3?anchor+1:0)<<8));
}
std::unordered_map<int, GateSource> gate_sources;
void refresh_gates() {
    Bytes changes;
    for (auto &[id, g] : gate_sources) {
        if (!exposed(g.x, g.y, g.z))
            continue;
        uint8_t buf[sizeof(HeaderBytes)];
        if (!copy(g.address, buf, sizeof buf) || at<Addr>(buf, 0) != g.vptr || at<int>(buf, 0x50) != id ||
            at<int>(buf, 8) != g.x || at<int>(buf, 12) != g.y || at<int>(buf, 32) != g.z)
            continue;
        auto flags = gate_state(buf,g.bridge);
        if (gates[id] == flags)
            continue;
        gates[id] = flags;
        append(changes, id);
        for (int a : {g.x, g.y, g.z, int(flags)})
            append(changes, int16_t(a));
    }
    if (!changes.empty())
        transport::enqueue('K', changes);
}
void finished_goods(Finishes &next, bool building, Addr p, std::string_view name, int id, int x, int y, int z,
                    uint16_t materialId) {
    using namespace wire;
    static const std::unordered_set<std::string_view> crafted = {
        "door", "bed", "chair", "table", "cabinet", "box", "statue", "slab", "book", "sheet", "hatch_cover",
        "bag", "backpack", "cloth", "thread", "skin_tanned", "pants", "gloves", "goblet", "flask", "bucket",
        "barrel", "bin", "bracelet", "earring", "ring", "coffin", "cage", "floodgate", "anvil"};
    name.remove_prefix(building ? 9 : 5);
    if (building && name == "hatch")
        name = "hatch_cover";
    bool composite = building && (name == "workshop" || name == "furnace");
    if (!crafted.contains(name) && !composite)
        return;
    uint64_t host = uint32_t(id) | (uint64_t(!building) << 32);
    Bytes body;
    append(body, host);
    for (int a : {x, y, z})
        append(body, int16_t(a));
    try {
        std::vector<size_t> worktops;
        auto component = [&](Addr item) {
            std::string itemClass = type(get<Addr>(item));
            if (!itemClass.starts_with("item_"))
                return;
            std::string_view part(itemClass.data() + 5, itemClass.size() - 5);
            bool bedding = building && name == "bed" && (part == "cloth" || part == "skin_tanned");
            if (!crafted.contains(part) || (part != name && !composite && !bedding))
                return;
            Finish f;
            f.item = get<int32_t>(item + 0x1c);
            if (!building && f.item != id)
                throw Lost{};
            // Item IDs are session-local monotonic counters. Host transfers
            // do not start a new generation.
            f.generation = uint32_t(transport::epoch);
            f.quality = get<int16_t>(item + 0xc2);
            f.wear = get<int16_t>(item + 0xa4);
            f.material = finish_id(get<int16_t>(item + 0xb8), get<int32_t>(item + 0xbc));
            f.matched = bedding ? Bedding : (part == name ? BodyPanel : Unassigned);
            if (name == "workshop" && part == "table" && materialId && f.material == materialId)
                f.matched = WorkSurface;
            Bytes details;
            auto improvements = vector_at(item + 0xd0, 256);
            for (auto imp : improvements) {
                auto name = type(get<Addr>(imp));
                static const std::unordered_map<std::string_view, Trim> types = {
                    {"itemimprovement_art_image", Image},    {"itemimprovement_sewn_image", Sewn},
                    {"itemimprovement_bands", Band},         {"itemimprovement_covered", Cover},
                    {"itemimprovement_rings_hanging", Ring}, {"itemimprovement_spikes", Spike},
                    {"itemimprovement_coloration", Dye},     {"itemimprovement_thread", Thread},
                    {"itemimprovement_cloth", wire::Fabric}, {"itemimprovement_illustration", Illustration},
                    {"itemimprovement_pages", Pages},        {"itemimprovement_writing", Writing}};
                auto it = types.find(name);
                if (it == types.end())
                    continue;
                Ornament o;
                o.type = it->second;
                o.quality = get<int16_t>(imp + 0x18);
                o.material = finish_id(get<int16_t>(imp + 8), get<int32_t>(imp + 12));
                std::vector<int32_t> contents;
                if (o.type == Pages || o.type == Writing) {
                    if (o.type == Pages)
                        o.page = get<int32_t>(imp + 0x28);
                    contents = values<int32_t>(imp + (o.type == Pages ? 0x30 : 0x28), 16000);
                    o.contents = uint16_t(contents.size());
                }
                if (o.type == Illustration)
                    o.page = get<int32_t>(imp + 0x38);
                if (o.type == Image || o.type == Sewn || o.type == Illustration) {
                    o.chunk = get<int32_t>(imp + 0x28);
                    o.sub = get<int16_t>(imp + 0x2c);
                    image_reference(o.chunk, o.sub);
                }
                if (o.type == Band)
                    o.shape = get<int32_t>(imp + 0x28);
                if (o.type == Cover) {
                    o.flags = get<uint32_t>(imp + 0x28);
                    o.shape = get<int32_t>(imp + 0x2c);
                }
                if (o.type == Dye || o.type == Thread || o.type == Sewn) {
                    Addr base = imp + (o.type == Sewn ? 0x40 : 0x28);
                    int index = get<int32_t>(base + 0x18);
                    auto dt = get<int16_t>(base);
                    if (index < 0 && dt >= 0)
                        index = get<int16_t>(material(dt, get<int32_t>(base + 4)) + 0x4e0);
                    if (index >= 0)
                        o.dye = rgb(index);
                }
                append(details, uint16_t(sizeof o + contents.size() * 4));
                append(details, o);
                for (auto content : contents)
                    append(details, content);
                ++f.count;
            }
            if (f.item != get<int32_t>(item + 0x1c) || itemClass != type(get<Addr>(item)) ||
                improvements != vector_at(item + 0xd0, 256))
                throw Lost{};
            append(body, uint32_t(sizeof f + details.size()));
            if (f.matched == WorkSurface)
                worktops.push_back(body.size() + offsetof(Finish, matched));
            append(body, f);
            body.insert(body.end(), details.begin(), details.end());
        };
        if (building) {
            auto members = vector_at(p + df::contents, 65535);
            for (auto ref : members) {
                if (!ref || get<int16_t>(ref + 8) != 2)
                    continue;
                auto item = get<Addr>(ref);
                if (!item)
                    throw Lost{};
                component(item);
                if (item != get<Addr>(ref) || get<int16_t>(ref + 8) != 2)
                    throw Lost{};
            }
            if (members != vector_at(p + df::contents, 65535))
                throw Lost{};
        } else
            component(p);
        if (worktops.size() > 1)
            for (auto offset : worktops)
                body[offset] = Unassigned;
        if (get<int32_t>(p + (building ? 0x50 : 0x1c)) != id)
            throw Lost{};
        if (body.size() > 14) {
            if (missingFinishes.erase(host))
                finishes.erase(host);
            next.emplace(host, std::move(body));
        }
    } catch (const Lost &) {
        if (auto old = finishes.find(host); old != finishes.end())
            next.emplace(host, old->second);
        missingFinishes.insert(host);
        Bytes unavailable;
        append(unavailable, host);
        transport::enqueue('P', unavailable, Unavailable);
    }
}
void send_finishes(Finishes next) {
    if (!new_materials.empty()) {
        send('M', new_materials);
        new_materials.clear();
    }
    Bytes patch, removed;
    for (auto &[host, b] : next) {
        auto prev = finishes.find(host);
        if (prev != finishes.end() && prev->second == b)
            continue;
        append(patch, uint32_t(b.size()));
        patch.insert(patch.end(), b.begin(), b.end());
    }
    for (auto &[host, b] : finishes)
        if (!next.contains(host))
            append(removed, host);
    if (!removed.empty())
        transport::enqueue('P', removed, wire::Erase);
    if (!patch.empty())
        transport::enqueue('P', patch, wire::Patch);
    finishes.swap(next);
}
