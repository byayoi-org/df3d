#include "voxel_relief.hpp"
#include <iostream>
#include <vector>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

using namespace voxel;

template<class Value>
void read_exact(std::istream &input, Value *data, size_t count) {
    if (!input.read(reinterpret_cast<char *>(data), count * sizeof(Value)))
        throw std::runtime_error("truncated input");
}

template<class Value>
void write_data(const Value *data, size_t count) {
    if (count && !std::cout.write(reinterpret_cast<const char *>(data), count * sizeof(Value)))
        throw std::runtime_error("write failed");
}

Grid read_grid(bool pages) {
    Coord extent;
    read_exact(std::cin, extent.data(), extent.size());
    Grid input(extent);
    if (!pages) {
        read_exact(std::cin, input.samples.data(), input.samples.size());
    } else {
        uint32_t count;
        read_exact(std::cin, &count, 1);
        std::vector<uint8_t> payload;
        for (uint32_t page = 0; page < count; ++page) {
            Coord origin;
            uint32_t length;
            read_exact(std::cin, origin.data(), origin.size());
            read_exact(std::cin, &length, 1);
            payload.resize(length);
            read_exact(std::cin, payload.data(), length);
            input.insert(payload, origin);
        }
    }
    return input;
}

template<class Attribute>
void send(const Mesh &mesh, const std::vector<Attribute> &attributes) {
    require(mesh.indices.size() <= UINT32_MAX, "index count overflow");
    const uint32_t header[] = {uint32_t(mesh.vertices.size()), uint32_t(mesh.indices.size())};
    write_data(header, 2);
    write_data(mesh.vertices.data(), mesh.vertices.size());
    write_data(mesh.normals.data(), mesh.normals.size());
    write_data(attributes.data(), attributes.size());
    write_data(mesh.indices.data(), mesh.indices.size());
    std::cout.flush();
}

using Tile = std::array<uint8_t, 4>;
constexpr int area = 18 * 18;
using Stack = std::array<Tile, 3 * area>;

// Same low byte as terrain.gd. Tree cells own eight rows, with the optional
// ground slab below them. Byte 3 holds a parent direction (8 + S/E/N/W)
// or the shared sides of a grounded halo tile. Its high nibble varies the bark.
constexpr int stem = 7, branch = 9, ground = 16, down = 32, up = 64;
// Stone forms use bits 4-5 for rotation, independent of the material tint.
constexpr int boulder = 10, pebbles = 11;
constexpr int cap_wall = 12, cap_ramp = 13, cap_floor = 14;
constexpr int built_slab = 15;
constexpr bool is_tree(int shape) { return shape >= stem && shape <= branch; }
constexpr bool is_cap(int shape) { return shape >= cap_wall && shape <= cap_floor; }
constexpr uint32_t grass_soil = 2 | (1 << 5);
constexpr uint32_t bark = 15 | (15 << 5);

// Tree tiles repurpose the two material bytes as a palette slot and a
// diameter percentage.
static bool fungus(const Tile &tile) { return tile[2] & 128; }
static float girth(const Tile &tile) {
    return std::clamp(int(tile[2] & 127), 72, 127) * .01f;
}

// The cap grows out from its supporting wall. Roll the exposed lips under
// and slope each rim towards the adjacent higher cells. Masks come from the
// full map, so even a halo sample sees the same profile on both sides.
static uint8_t cap_density(const Tile &tile, float x, float y, float z) {
    const float edge[] = {8-z, 8-x, z, x};
    const int sides = tile[3] & 15, walls = tile[3] >> 4;
    const int shape = tile[0] & 15;
    // A young mushroom often occupies just a wall and its walkable top.
    // Sample the same bell on the last two rows of both layers. A flat
    // slab here would poke through the rounded shoulders of the bell.
    if (!sides && (shape == cap_wall || (shape == cap_floor && (tile[0] & down)))) {
        const float h = shape == cap_floor ? y + 8 : y;
        const float radial = std::hypot(x-4, z-4);
        // Leave one empty sample on either side of a neighbouring cap
        // belonging to another species, even at the widest point.
        float radius = tile[2] ? 3.32f : 3.96f;
        if (!(tile[0] & down) && h < 3.5f)
            radius -= (radius - 1.86f) * std::sqrt(1.f-h/3.5f);
        if (!(tile[0] & up) && h > 4.2f)
            radius *= std::sqrt(std::max(0.f, 1.f - std::pow((h-4.2f)/3.8f, 2.f)));
        return uint8_t(std::clamp(.5f + radius - radial, 0.f, 1.f) * 255 + .5f);
    }
    float rim = 8, high = 8;
    for (int i = 0; i < 4; ++i) {
        if (!(sides & (1 << i))) rim = std::min(rim, edge[i]);
        if (walls & (1 << i)) high = std::min(high, edge[i]);
    }
    float top = 8, bottom = 0;
    if (shape == cap_floor) {
        top = 0;
        bottom = -2;
    } else if (shape == cap_ramp) {
        top = walls ? 1.3f + 6.7f * (1 - high*high/64) : 1.4f + .8f*rim;
    }
    if (!(tile[0] & up)) top -= .12f * std::pow(std::max(0.f, 4.5f-rim), 2.f);
    if (!(tile[0] & down) && shape != cap_floor) bottom += .15f * std::pow(std::max(0.f, 4.5f-rim), 2.f);
    // Round exposed corners, including ends of narrow lobes.
    float dx = 0, dz = 0;
    if (!(sides & 2)) dx = std::max(dx, x-4);
    if (!(sides & 8)) dx = std::max(dx, 4-x);
    if (!(sides & 1)) dz = std::max(dz, z-4);
    if (!(sides & 4)) dz = std::max(dz, 4-z);
    const float lip = 3.88f - std::hypot(dx, dz);
    const float distance = std::min({top-y, y-bottom, lip});
    return uint8_t(std::clamp(.5f + distance, 0.f, 1.f) * 255 + .5f);
}

struct Wood {
    struct Arm {
        Point delta, bend;
        float inverse_length_sq, radius, taper;
        int direction;
        bool twig;
    };
    Point center;
    std::array<Arm, 6> arms;
    int count = 0;
    int base_edges = 0;
    bool rooted = false;
    bool stipe = false;
    float scale = 1;

    static constexpr int steps[] = {18, 1, -18, -1};

    static bool in_bounds(int index, int step) {
        const int x = index % 18 + step % 18, z = index / 18 % 18 + step / 18;
        return x >= 0 && x < 18 && z >= 0 && z < 18;
    }

    static int shared_base(const Stack &tiles, int index) {
        if (!(tiles[index][0] & ground)) return 0;
        int mask = tiles[index][3] & 15;
        for (int i = 0; i < 4; ++i) {
            if (!in_bounds(index, steps[i])) continue;
            const auto &other = tiles[index + steps[i]];
            if (is_tree(other[0] & 15) && (other[0] & ground) && other[1] == tiles[index][1]) mask |= 1 << i;
        }
        return mask;
    }

    static int parent(const Tile &tile) {
        return tile[0] & ground ? 0 : tile[3] & 15;
    }

    static Point joint(const Tile &tile, int edges) {
        // Start each limb inside the merged trunk, towards its shared faces.
        // Both halves of a connection must use this same anchor.
        if (edges) {
            const float x = 4 + (edges & 2 ? 2.f : 0.f) - (edges & 8 ? 2.f : 0.f);
            const float z = 4 + (edges & 1 ? 2.f : 0.f) - (edges & 4 ? 2.f : 0.f);
            return {x, 3.f, z};
        }
        const int seed = tile[3] >> 4;
        const int shape = tile[0] & 15;
        // Keep a winding stalk within the central stem of the instanced
        // fungal spray. Varying its height avoids a grid of level branches.
        if (shape == branch && fungus(tile))
            return {4 + .32f * ((seed & 3) - 1.5f), 4 + .46f * ((seed * 7 % 5) - 2),
                    4 + .32f * ((seed >> 2) - 1.5f)};
        const float spread = shape == stem ? (fungus(tile) ? .43f : .68f) : .88f;
        const bool lateral = tile[3] & 8;
        // Start low at a supporting column, climbing diagonally through
        // the next tile. Keep leaf-bearing tips closer to the crown centre.
        const float height = shape == branch ? 4.55f : (lateral ? 5.65f : 2.3f);
        Point result = {4 + spread * ((seed & 3) - 1.5f), height + .33f * ((seed * 7 % 5) - 2),
                        4 + spread * ((seed >> 2) - 1.5f)};
        if (lateral) {
            const int dir = tile[3] & 3;
            const float lean = shape == branch ? .35f : 1.18f;
            result[(dir & 1) ? 0 : 2] += dir < 2 ? lean : -lean;
        }
        return result;
    }

    static float width(const Tile &tile) {
        const int shape = tile[0] & 15;
        const float variation = float(tile[3] >> 4) * .009f;
        const float scale = girth(tile);
        if (tile[0] & ground) return (1.63f + variation) * scale;
        if (shape == branch) return (fungus(tile) ? .63f : .71f) + variation;
        if (!(tile[0] & up)) return (.84f + variation) * scale;
        if (shape == stem) return (1.13f + variation) * scale;
        return ((tile[0] & down ? 1.17f : .95f) + variation) * scale;
    }

    void connect(Point end, float radius, float tip, int direction, Point bend = {}, bool twig = false) {
        Point d{};
        float length_sq = 0;
        for (int i = 0; i < 3; ++i) {
            d[i] = end[i] - center[i];
            length_sq += d[i] * d[i];
        }
        arms[count++] = {d, bend, 1.f / length_sq, radius, tip - radius, direction, twig};
    }

    void prepare(const Stack &tiles, int index) {
        const auto &tile = tiles[index];
        base_edges = shared_base(tiles, index);
        center = joint(tile, base_edges);
        rooted = tile[0] & ground;
        stipe = fungus(tile);
        scale = girth(tile);
        const float radius = width(tile);
        // Each half uses the same two joints, including in the neighbouring
        // section's halo. Avoid a solid lattice between adjacent leaf clusters.
        for (int i = 0; i < 4; ++i) {
            const int step = steps[i];
            if (!in_bounds(index, step)) continue;
            const auto &other = tiles[index + step];
            const int kind = other[0] & 15;
            if (!is_tree(kind)) continue;
            if (parent(tile) != 8 + i && parent(other) != 8 + (i ^ 2)) continue;
            auto end = joint(other, shared_base(tiles, index + step));
            end[0] += 8 * (step % 18);
            end[2] += 8 * (step / 18);
            // Use a symmetric bend so the two halves meet on the same arc.
            const int seed = (tile[3] ^ other[3]) >> 4;
            Point bend{};
            const bool sprig = kind == branch || (tile[0] & 15) == branch;
            // Bend a small offshoot towards the middle of its own cell.
            bend[1] = (sprig ? (center[1]+end[1] < 8 ? .46f : -.72f) : -.42f) + .15f * (seed & 3);
            bend[i & 1 ? 2 : 0] = .42f * ((seed >> 2) - 1.5f);
            const float limit = sprig ? .98f : 1.24f;
            connect(end, std::min(radius, limit), std::min(width(other), limit), i, bend, kind == branch);
        }
        for (int direction : {-1,1}) {
            if (!(tile[0] & (direction < 0 ? down : up))) continue;
            const int next = index + direction * area;
            const bool neighbour = next >= 0 && next < int(tiles.size()) && is_tree(tiles[next][0] & 15);
            // The merged volume supplies the foot and the cut cap. Only grow
            // a shoulder where a visible upper limb actually comes down.
            if (base_edges && (direction < 0 || !neighbour || !(tiles[next][0] & down))) continue;
            Point end{center[0], direction < 0 ? 0.f : 8.f, center[2]};
            // A section cut through a continuing stem keeps its full width.
            float tip = radius;
            if (direction < 0 && rooted) {
                end = {4,0,4};
                tip = (stipe ? 2.12f : 2.8f) * scale;
            } else if (neighbour) {
                const auto other = joint(tiles[next], shared_base(tiles, next));
                end[0] = (center[0] + other[0]) * .5f;
                end[2] = (center[2] + other[2]) * .5f;
                tip = (radius + width(tiles[next])) * .5f;
            } else if (direction > 0 && stipe && next < int(tiles.size()) && is_cap(tiles[next][0] & 15)) {
                tip = radius * 1.06f;
            }
            connect(end, radius, tip, direction > 0 ? 4 : 5);
        }
    }

    // A shared side extends the trunk radius across the tile boundary.
    // Between two opposite neighbours the whole axis stays filled.
    static float base_distance(float coord, bool low, bool high) {
        if (low && high) return 0;
        if (low) return coord * .5f;
        if (high) return (8 - coord) * .5f;
        return coord - 4;
    }

    uint8_t density(float x, float y, float z) const {
        const float a = x - center[0], b = y - center[1], c = z - center[2];
        float fill = 0;
        // The interior faces of a multi-cell trunk are solid, including
        // the common corner of a 2x2 base.
        if (base_edges) {
            const float dx = base_distance(x, base_edges & 8, base_edges & 2);
            const float dz = base_distance(z, base_edges & 4, base_edges & 1);
            const float r = (stipe ? 3.17f - y * .05f : 3.65f - y * .12f) * (.65f + .35f * scale);
            fill = .5f + (r*r - dx*dx - dz*dz) / (2*r);
        }
        const float reach[] = {z, x, 8-z, 8-x, y, 8-y};
        for (int i = 0; i < count; ++i) {
            const auto &[d, bend, inv, radius, taper, dir, twig] = arms[i];
            // The first two samples at a shared face must be independent
            // of neighbours beyond the opposite face of this halo tile.
            if (reach[dir] < 2 || (twig && (y < 2 || y > 6))) continue;
            const float t = std::clamp((a*d[0] + b*d[1] + c*d[2]) * inv, 0.f, 1.f);
            const float arc = 4*t*(1-t);
            const float dx = a - t*d[0] - arc*bend[0], dy = b - t*d[1] - arc*bend[1], dz = c - t*d[2] - arc*bend[2];
            float r = radius + taper*t;
            if (stipe)
                r += std::min(.12f, .1f*r) * std::cos(7*std::atan2(dz,dx) + .15f*b);
            else if (rooted && d[1] < 0 && y < center[1])
                r += .65f * scale * t*t * std::cos(5*std::atan2(dz,dx) + center[0]);
            // Polynomial smooth union rounds the crotch between two limbs.
            const float value = .5f + r - std::sqrt(dx*dx + dy*dy + dz*dz);
            const float blend = std::max(0.f, .83f - std::abs(fill-value)) * std::min(1.f, t * 5);
            fill = std::max(fill,value) + blend*blend/(4*.83f);
        }
        return uint8_t(std::clamp(fill, 0.f, 1.f) * 255 + .5f);
    }
};

// Extract once with the full halo. Only split the index stream after fitting
// the density field, so both sides of a page boundary share identical samples.
void send_pages(Mesh &mesh, const Stack &tiles) {
    std::array<Mesh,4> pages;
    std::vector<std::array<uint32_t,4>> remap(mesh.vertices.size());
    for (size_t first=0; first<mesh.indices.size(); first+=3) {
        const auto &a = mesh.vertices[mesh.indices[first]];
        const auto &b = mesh.vertices[mesh.indices[first+1]];
        const auto &c = mesh.vertices[mesh.indices[first+2]];
        const int page = (a[0]+b[0]+c[0] >= 24) + 2*(a[2]+b[2]+c[2] >= 24);
        auto &part = pages[page];
        for (size_t j=first; j<first+3; ++j) {
            const auto v = mesh.indices[j];
            auto &local = remap[v][page];
            if (!local) {
                const auto &p = mesh.vertices[v];
                const auto &n = mesh.normals[v];
                part.vertices.push_back(p);
                part.normals.push_back(n);
                auto attr = mesh.styles[v];
                // Sample slightly inside the owner. The last float carries two
                // Q8 weights and eight independent bits of surface treatment.
                const int x = std::clamp(int(std::floor(p[0]-.075f*n[0]))+1,0,17);
                const int z = std::clamp(int(std::floor(p[2]-.075f*n[2]))+1,0,17);
                const int y = std::clamp(int(std::floor(p[1]-.075f*n[1]+.25f))+1,0,2);
                const auto &tile = tiles[x+18*z+area*y];
                if ((tile[0]&15) <= 6)
                    attr[3] += float((tile[0]>>4) * 65536u);
                part.styles.push_back(attr);
                local = uint32_t(part.vertices.size());
            }
            part.indices.push_back(local-1);
        }
    }
    for (auto &part : pages) send(part,part.styles);
}

void scene() {
    Stack tiles{};
    std::array<uint8_t, 128> soil;
    std::array<uint8_t, 512> rock, ramp;
    std::array<std::array<uint8_t, 512>, 2> stones;
    read_exact(std::cin, soil.data(), soil.size());
    read_exact(std::cin, rock.data(), rock.size());
    read_exact(std::cin, ramp.data(), ramp.size());
    for (auto &brush : stones) read_exact(std::cin, brush.data(), brush.size());
    while (std::cin.peek() != EOF) {
        read_exact(std::cin, tiles.data(), tiles.size());
        uint32_t count;
        read_exact(std::cin, &count, 1);
        require(count <= 5*256, "invalid carved face count");
        std::vector<Cut> cuts(count);
        if (count) read_exact(std::cin, cuts.data(), cuts.size());
        Grid grid({128, 10, 128});
        grid.styles.resize(grid.samples.size());
        grid.owned.resize(grid.samples.size());
        std::array<Wood, 3 * area> wood;
        bool has_details = false;
        for (int i = 0; i < 3 * area; ++i) {
            const auto &entry = tiles[i];
            if (!entry[0] || entry[0] == built_slab) continue;
            const int shape = entry[0] & 15;
            const bool tree = is_tree(shape) && entry[0] < 128;
            const bool cap = is_cap(shape) && entry[0] < 128;
            const bool stone = (shape == boulder || shape == pebbles) && entry[0] < 64;
            require((tree || cap) ? entry[1] < 128 :
                    ((shape <= 6 && entry[0] < 128) || stone) && (entry[1]&31) < 23 && (entry[2]&31) < 23, "invalid scene tile");
            if (tree) wood[i].prepare(tiles, i);
            has_details |= tree || stone || cap;
        }
        for (int depth = 0; depth < grid.size[2]; ++depth) {
            for (int col = 0; col < grid.size[0]; ++col) {
                const int east = col + 8 - halo, south = depth + 8 - halo;
                const int local_x = east % 8, local_z = south % 8;
                const int rotated_x[] = {local_x, 7 - local_z, 7 - local_x, local_z};
                const int rotated_z[] = {local_z, local_x, 7 - local_z, 7 - local_x};
                // The 2-sample slab and 8-sample wall have an 8-sample pitch.
                // Merge by maximum density; on a tie the upper slab owns the sample.
                for (int level = -1; level <= 1; ++level) {
                    const int index = (level + 1) * area + east / 8 + south / 8 * 18;
                    const auto &tile = tiles[index];
                    const int shape = tile[0] & 15;
                    if (!shape || shape == built_slab) continue;
                    const bool tree = is_tree(shape);
                    const bool cap = is_cap(shape);
                    // The DF palette uses 12 bits, split around stone_detail (18).
                    // Keep the packed integer exactly representable by CUSTOM0 floats.
                    uint32_t style = (tile[1]&31) | ((tile[2]&31) << 5) | (tile[3] << 10);
                    if (tree || cap)
                        style = bark | (tile[1] << 10);
                    else if (tile[1]&128)
                        style |= (1u<<23) | ((tile[1]&96)<<14) | ((tile[2]&96)<<16);
                    const int first = (tree && !(tile[0] & ground)) || (cap && shape != cap_floor) ? 2 : 0;
                    // A separate brush occupies the top .24 of this storey.
                    // End inside it at 7/8: 8/8 fights the walking surface,
                    // while 6/8 would leave a gap below the slab.
                    const bool covered = level < 1 && tiles[index + area][0] == built_slab;
                    const int end = (shape == 1 || shape == cap_floor) ? 2 : (covered ? 9 : 10);
                    for (int row = first; row < end; ++row) {
                        const int y = row + halo + 8 * level;
                        if (y < 0 || y >= grid.size[1]) continue;
                        uint8_t density;
                        if (cap) density = cap_density(tile, local_x + .5f, row - 1.5f, local_z + .5f);
                        else if (row < 2) density = soil[local_x + 8 * row + 16 * local_z];
                        else if (shape == 2) {
                            density = rock[local_x + 8 * (row - 2) + 64 * local_z];
                            // Polished stone retains a plane. Quarry cuts keep
                            // shoulders from the same rock brush between strokes.
                            if (tile[0] & 32) density = 255;
                            else if (tile[0] & 16) {
                                int band = ((row+local_x/3+local_z/3) % 3) * 11;
                                density = uint8_t(145 + (density * 87)/255 + band);
                            }
                        }
                        else if (tree) density = wood[index].density(local_x + .5f, row - 1.5f, local_z + .5f);
                        else {
                            const int turn = shape >= boulder ? tile[0] >> 4 : shape - 3;
                            const auto &brush = shape >= boulder ? stones[shape - boulder] : ramp;
                            density = brush[rotated_x[turn] + 8 * (row - 2) + 64 * rotated_z[turn]];
                        }
                        const auto i = grid.at(col, y, depth);
                        if (!density || density < (grid.samples[i] >> 8)) continue;
                        grid.samples[i] = (density << 8) | 1;
                        grid.styles[i] = row < 2 && tree ? grass_soil : style;
                        if ((shape == boulder || shape == pebbles) && row >= 1) grid.styles[i] |= stone_detail;
                        grid.owned[i] = level == 0;
                    }
                }
            }
        }
        Mesh mesh = Surface(grid).build();
        if (has_details) refine_details(grid, mesh);
        for (auto &point : mesh.vertices) {
            point = {point[0] / 8, (point[1] - 2) / 8, point[2] / 8};
        }
        if (count) Relief(cuts).carve(mesh);
        send_pages(mesh, tiles);
    }
}

int main(int argc, char **argv) {
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    std::ios::sync_with_stdio(false);
    std::cin.tie(nullptr);
    try {
        const std::string mode = argc > 1 ? argv[1] : "";
        if (mode == "stack")
            scene();
        else if (mode == "region") {
            const Grid grid = read_grid(true);
            write_data(grid.samples.data(), grid.samples.size());
        } else if (mode == "mesh" || mode == "mesh-wide" || mode == "terrain" || mode == "terrain-wide" || mode == "terrain-area" || mode == "terrain-area-wide" || mode == "field") {
            Grid grid = read_grid(false);
            if (mode.starts_with("terrain-area")) {
                grid.regions.resize(grid.samples.size());
                read_exact(std::cin, grid.regions.data(), grid.regions.size());
            }
            grid.prepare();
            if (mode != "field") {
                if (mode.starts_with("terrain")) {
                    // Retain special densities in the smoothing stencil. Only an ordinary
                    // inside endpoint owns a terrain quad; buildings use their own faces.
                    grid.owned.resize(grid.samples.size());
                    for (size_t i = 0; i < grid.samples.size(); ++i)
                        grid.owned[i] = (grid.samples[i] & 255) < 128;
                }
                const Mesh mesh = Surface(grid, mode.ends_with("-wide")).build();
                send(mesh, mesh.layers);
            } else {
                for (int depth = halo; depth < grid.size[2] - halo; ++depth)
                    for (int row = halo; row < grid.size[1] - halo; ++row)
                        for (int col = halo; col < grid.size[0] - halo; ++col) {
                            const float value = grid.scalar(grid.at(col, row, depth));
                            write_data(&value, 1);
                        }
            }
        } else throw std::runtime_error("unknown voxel operation");
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
