#pragma once

#include "voxel_codec.hpp"
#include <cmath>
#include <limits>
#include <vector>

namespace voxel {
using Point = std::array<float, 3>;
using Coord = std::array<int32_t, 3>;
using Layers = std::array<uint8_t, 8>;
constexpr int halo = 3;
// The scene's opaque masks contribute density but own neither mesh faces
// nor a material. Bit 3 of the treatment byte locks their shared vertices.
constexpr uint16_t mask_sample = 0xff00;
constexpr uint32_t mask_contact = 1u << 19;

struct Grid {
    Coord size;
    std::array<ptrdiff_t, 3> stride;
    std::vector<uint16_t> samples;
    // Scene styles never occupy the 7-bit terrain material namespace.
    std::vector<uint32_t> styles;
    std::vector<uint8_t> owned;
    // Low byte is the one-based fog row, high byte the active Gameplay level + 1.
    std::vector<uint16_t> regions;

    explicit Grid(Coord extent) : size(extent) {
        size_t total = 1;
        for (int axis = 0; axis < 3; ++axis) {
            require(size[axis] > 0 && size[axis] <= INT32_MAX - 2 * halo, "invalid volume dimensions");
            stride[axis] = total;
            size[axis] += 2 * halo;
            require(total <= samples.max_size() / size[axis], "volume size overflow");
            total *= size[axis];
        }
        samples.resize(total);
    }
    ptrdiff_t at(int col, int row, int depth) const {
        return col + stride[1] * row + stride[2] * depth;
    }
    void insert(Bytes page, Coord origin) {
        tile(page, [&](int block_x, int block_y, int block_z, int count, uint16_t uniform, const Brick *brick) {
            const int left = origin[0] + halo + 8 * block_x;
            const int bottom = origin[1] + halo + 8 * block_y;
            const int back = origin[2] + halo + 8 * block_z;
            if (left >= size[0] || left + 8 <= 0 || back >= size[2] || back + 8 <= 0 ||
                bottom >= size[1] || bottom + count * 8 <= 0) return;
            const int first = std::max(0, left), last = std::min(size[0], left + 8);
            for (int depth = std::max(0, back); depth < std::min(size[2], back + 8); ++depth) {
                for (int row = std::max(0, bottom); row < std::min(size[1], bottom + 8 * count); ++row) {
                    auto target = samples.begin() + at(first, row, depth);
                    if (brick) {
                        const int src = first - left + 8 * (row - bottom) + 64 * (depth - back);
                        std::copy_n(brick->begin() + src, last - first, target);
                    } else std::fill_n(target, last - first, uniform);
                }
            }
        });
    }
    void prepare() {
        for (size_t index = 0; index < samples.size(); ++index) {
            const int material = samples[index] & 255;
            if (!material) samples[index] = 0;
            if (material < 128) continue;
            int fill = ((samples[index] >> 8) & 15) * 17;
            if ((index / size[0] + 1) % size[1] != 0) {
                const uint16_t above = samples[index + stride[1]];
                const int kind = above & 255, density = above >> 8;
                if (kind && kind < 128 && density > 128 && density > fill) fill += (density - fill) / 2;
            }
            samples[index] = material | (fill << 8);
        }
    }
    float scalar(ptrdiff_t index) const {
        const uint16_t *center = samples.data() + index;
        int sum = 0, minimum = 255, maximum = 0;
        for (auto step : stride) {
            minimum = std::min({minimum, center[-step] >> 8, center[step] >> 8});
            maximum = std::max({maximum, center[-step] >> 8, center[step] >> 8});
        }
        for (int depth = -1; depth <= 1; ++depth) {
            for (int row = -1; row <= 1; ++row) {
                const auto line = center + at(0, row, depth);
                sum += (line[-1] >> 8) + (line[0] >> 8) + (line[1] >> 8);
            }
        }
        const float density = (*center >> 8) / 255.f;
        const float base = .5f - density;
        const float gate = base <= 0 ? minimum / 255.f : 1.f - maximum / 255.f;
        float shape = base * (1.f + .732f * std::min(2.f * gate, 1.f));
        const float smooth = 3.f * (.5f - (sum / 255.f) / 27.f);
        if ((*center & 255) < 128) shape += .5f * (shape - smooth);
        const float offset = 2.f * density - 1.f;
        const float weight = std::sqrt(1.f - offset * offset);
        const float blend = (1.f - weight) * smooth + weight * shape;
        return shape <= 0 ? std::min(blend, .75f * shape) : std::max(blend, .75f * shape);
    }
};

struct Mesh {
    std::vector<Point> vertices, normals;
    std::vector<Layers> layers;
    std::vector<std::array<float, 4>> styles;
    std::vector<uint32_t> indices;
    std::vector<Coord> sourceCells, faceOwners;
};

inline int corner(int number, int axis) { return (number >> axis) & 1; }

inline Layers material_weights(const Grid &grid, ptrdiff_t cell, Point local, Point normal, Mesh &mesh, bool wide) {
    struct Slot { uint32_t id; int weight; };
    std::array<Slot, 16> slots{};
    const bool styled = !grid.styles.empty();
    int total = 0;
    uint8_t special = 0;
    uint32_t contact = 0;
    for (int i = 0; i < (wide ? 64 : 8); ++i) {
        Coord offset;
        float distance = 0;
        bool inner = true;
        for (int axis = 0; axis < 3; ++axis) {
            offset[axis] = wide ? ((i >> (2*axis)) & 3) - 1 : corner(i, axis);
            inner &= offset[axis] == 0 || offset[axis] == 1;
            distance += normal[axis] * (local[axis] - offset[axis]);
        }
        const auto index = cell + grid.at(offset[0],offset[1],offset[2]);
        const auto sample = grid.samples[index];
        const uint8_t material = sample & 255;
        if (styled && inner && sample == mask_sample) contact = mask_contact;
        if (material >= 128 && inner) ++special;
        if (!material || material >= 128 || !(grid.samples[index] >> 8)) continue;
        const uint32_t key = styled ? grid.styles[index] + 1 : material;
        size_t pos = 0;
        while (pos < slots.size() && slots[pos].id && slots[pos].id != key) ++pos;
        if (pos == slots.size()) continue;
        const int contribution = 1 + int(255.f * std::clamp(1.f - 1.25f * distance, 0.f, 1.f));
        total += contribution;
        slots[pos].id = key;
        slots[pos].weight += contribution;
        while (pos && slots[pos].weight > slots[pos - 1].weight) {
            std::swap(slots[pos], slots[pos - 1]);
            --pos;
        }
    }
    const auto w1 = uint8_t(256 * slots[1].weight / std::max(total, 1));
    const auto w2 = uint8_t(256 * slots[2].weight / std::max(total, 1));
    if (styled) {
        auto style = [&](int i) { return slots[i].id ? float(slots[i].id - 1) : 0.f; };
        mesh.styles.push_back({style(0), style(1), style(2), float(contact | w1 | (w2 << 8))});
        return {};
    }
    const uint16_t region = grid.regions.empty() ? 0 : grid.regions[cell];
    return {uint8_t(slots[0].id), uint8_t(slots[1].id), uint8_t(slots[2].id), w1, w2, special, uint8_t(region), uint8_t(region >> 8)};
}

class Surface {
    const Grid &grid;
    Mesh mesh;
    bool wide, provenance;
    std::vector<float> field;
    std::vector<uint32_t> cells;
    std::array<ptrdiff_t, 8> offsets;

    float scalar(ptrdiff_t index) {
        float &value=field[index];
        if (value==std::numeric_limits<float>::infinity()) value=grid.scalar(index);
        return value;
    }
    bool solid(ptrdiff_t index) {
        // Smoothing contributes at most 0.25 to 1.5 * shape and the
        // final blend preserves its sign. Outside the middle third the
        // density alone therefore decides whether an edge crosses.
        const int density=grid.samples[index] >> 8;
        if (density<85) return false;
        if (density>170) return true;
        return scalar(index)<0;
    }
    uint32_t vertex(ptrdiff_t cell) {
        auto &cached = cells[cell];
        if (cached != UINT32_MAX) return cached;
        // Only cells used by a face need the full 27-sample stencil.
        float values[8];
        for (int i=0;i<8;++i) values[i]=scalar(cell+offsets[i]);
        Point local{}, normal{};
        int crossings = 0;
        for (int start = 0; start < 8; ++start) {
            const float first = values[start];
            for (int axis = 0; axis < 3; ++axis) {
                normal[axis] += (corner(start, axis) - .5f) * first;
                if (corner(start, axis)) continue;
                const int end = start | (1 << axis);
                const float second = values[end];
                if ((first < 0) == (second < 0)) continue;
                for (int component = 0; component < 3; ++component)
                    local[component] += (corner(start, component) * second - corner(end, component) * first) / (second - first);
                ++crossings;
            }
        }
        if (!crossings) throw std::runtime_error("no crossing for active cell");
        const float length_sq = normal[0]*normal[0] + normal[1]*normal[1] + normal[2]*normal[2];
        const float scale = length_sq <= 1.e-20f ? 0.f : 1.f / std::sqrt(length_sq);
        Point position;
        for (int axis = 0; axis < 3; ++axis) {
            normal[axis] *= scale;
            local[axis] /= crossings;
            const int origin = cell / grid.stride[axis] % grid.size[axis] - halo;
            position[axis] = origin + .5f + local[axis];
        }
        if (mesh.vertices.size() >= UINT32_MAX) throw std::overflow_error("32-bit index overflow");
        cached = uint32_t(mesh.vertices.size());
        if(provenance) {
            Coord at;
            for(int a=0;a<3;++a)at[a]=int(cell/grid.stride[a]%grid.size[a])-halo;
            mesh.sourceCells.push_back(at);
        }
        mesh.vertices.push_back(position);
        mesh.normals.push_back(normal);
        auto layers=material_weights(grid, cell, local, normal, mesh, wide);
        if (grid.styles.empty()) mesh.layers.push_back(layers);
        return cached;
    }

    void face(ptrdiff_t base, int axis, bool reverse) {
        static constexpr int around[3][4] = {{0,4,6,2}, {0,1,5,4}, {1,0,2,3}};
        if(provenance) {
            auto solid=base+(reverse?grid.stride[axis]:0);
            Coord at;
            for(int a=0;a<3;++a)at[a]=int(solid/grid.stride[a]%grid.size[a])-halo;
            mesh.faceOwners.push_back(at);
        }
        uint32_t quad[4];
        for (int index = 0; index < 4; ++index)
            quad[index] = vertex(base - offsets[around[axis][reverse ? 3 - index : index]]);
        mesh.indices.insert(mesh.indices.end(), {quad[0], quad[1], quad[2], quad[0], quad[2], quad[3]});
    }
public:
    explicit Surface(const Grid &input, bool expanded = false, bool keepCells=false) :
        grid(input), wide(expanded), provenance(keepCells),
        field(grid.samples.size(),std::numeric_limits<float>::infinity()), cells(field.size(), UINT32_MAX) {
        for (int index = 0; index < 8; ++index)
            offsets[index] = grid.at(corner(index, 0), corner(index, 1), corner(index, 2));
    }
    Mesh build() {
        const auto &size = grid.size;
        for (int depth = halo; depth < size[2] - halo; ++depth)
            for (int row = halo; row < size[1] - halo; ++row)
                for (int col = halo; col < size[0] - halo; ++col) {
                    const auto index = grid.at(col, row, depth);
                    if ((!grid.owned.empty() && !grid.owned[index]) || !solid(index)) continue;
                    for (int axis = 0; axis < 3; ++axis) {
                        const auto step = grid.stride[axis];
                        if (!solid(index + step)) face(index, axis, false);
                        if (!solid(index - step)) face(index - step, axis, true);
                    }
                }
        return std::move(mesh);
    }
};
}
