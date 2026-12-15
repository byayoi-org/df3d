#pragma once

#include "voxel_surface.hpp"
#include <unordered_map>

namespace voxel {

// Scene styles use 10 material bits and 8 tint bits. Keep the extra detail
// flag separate so an ordinary rock wall needs no subdivision.
constexpr uint32_t stone_detail = 1u << 18;

// Reconstruct the density and its gradient in sample space. The cubic
// B-spline's 4x4x4 support fits inside the same halo as the terrain stencil.
inline void fit_density(const Grid &grid, Point &p, Point &normal) {
    std::array<float, 4> w[3], dw[3];
    Coord start;
    for (int axis = 0; axis < 3; ++axis) {
        const float x = p[axis] - .5f;
        const int cell = int(std::floor(x));
        const float t = x - cell, s = 1 - t;
        start[axis] = cell + halo - 1;
        w[axis] = {s*s*s/6, (4-6*t*t+3*t*t*t)/6, (4-6*s*s+3*s*s*s)/6, t*t*t/6};
        dw[axis] = {-.5f*s*s, 1.5f*t*t-2*t, 2*s-1.5f*s*s, .5f*t*t};
    }
    float density = 0;
    Point g{};
    for (int z = 0; z < 4; ++z) {
        for (int y = 0; y < 4; ++y) {
            const auto line = grid.samples.data() + grid.at(start[0], start[1]+y, start[2]+z);
            float value = 0, slope = 0;
            for (int x = 0; x < 4; ++x) {
                const float fill = float(line[x] >> 8) / 255;
                value += w[0][x] * fill;
                slope += dw[0][x] * fill;
            }
            density += value * w[1][y] * w[2][z];
            g[0] += slope * w[1][y] * w[2][z];
            g[1] += value * dw[1][y] * w[2][z];
            g[2] += value * w[1][y] * dw[2][z];
        }
    }
    const float length = std::sqrt(g[0]*g[0]+g[1]*g[1]+g[2]*g[2]);
    if (length < .04f) {
        const float magnitude = std::sqrt(normal[0]*normal[0]+normal[1]*normal[1]+normal[2]*normal[2]);
        if (magnitude > 0) {
            for (auto &v : normal) v /= magnitude;
        } else {
            normal = {0, 1, 0};
        }
        return;
    }
    // A slightly lower isovalue offsets the rounding loss on narrow limbs.
    // Avoid dividing the step by a weak gradient at the tip, where even
    // the centre of the twig may be below this isovalue.
    const float step = std::clamp((density - .415f) / std::max(length,.48f), -.075f, .24f);
    for (int axis = 0; axis < 3; ++axis) {
        normal[axis] = -g[axis] / length;
        p[axis] += step * normal[axis];
    }
}

// A marked edge has a single midpoint shared by both incident faces.
template<class Midpoint, class Complete>
void split_edges(Mesh &mesh, const std::vector<uint8_t> &detail, Midpoint midpoint, Complete complete) {
    auto triangles = std::move(mesh.indices);
    mesh.indices.clear();
    mesh.indices.reserve(triangles.size());
    for (size_t i = 0; i < triangles.size(); i += 3) {
        const uint32_t a = triangles[i], b = triangles[i+1], c = triangles[i+2];
        const int mask = detail[a] | (detail[b] << 1) | (detail[c] << 2);
        if (mask == 7) {
            complete(a,b,c);
            const auto ab = midpoint(a,b,c), bc = midpoint(b,c,a), ca = midpoint(c,a,b);
            mesh.indices.insert(mesh.indices.end(), {a,ab,ca, ab,b,bc, ca,bc,c, ab,bc,ca});
        } else if (mask == 3 || mask == 5 || mask == 6) {
            // A transition triangle shares exactly one subdivided edge.
            const auto u = !detail[a] ? b : (!detail[b] ? c : a);
            const auto v = !detail[a] ? c : (!detail[b] ? a : b);
            const auto w = !detail[a] ? a : (!detail[b] ? b : c);
            const auto mid = midpoint(u,v,w);
            mesh.indices.insert(mesh.indices.end(), {u,mid,w, mid,v,w});
        } else {
            mesh.indices.insert(mesh.indices.end(), {a,b,c});
        }
    }
}

// Refine wood and stone. Both owners of an edge use its original endpoints
// and the same density samples, including across levels and block boundaries.
inline void refine_details(const Grid &grid, Mesh &mesh) {
    constexpr int bark = 15; // Brushes.Mat.BARK
    auto pure = [](const std::array<float, 4> &s) {
        if (uint32_t(s[3]) & mask_contact) return false;
        for (int i = 0; i < 3; ++i) {
            if (i && !s[i]) continue;
            const auto key = uint32_t(s[i]);
            if (!(key & stone_detail) && (key & 1023) != (bark | (bark << 5))) return false;
        }
        return true;
    };
    const size_t original = mesh.vertices.size();
    std::vector<uint8_t> detail(original);
    for (size_t i = 0; i < original; ++i) detail[i] = pure(mesh.styles[i]);
    // Loop subdivision on complete neighbourhoods. An open ring
    // indicates a chunk boundary, a level cut or a transition to soil.
    struct Ring { Point sum{}; unsigned neighbours = 0, faces = 0; };
    struct Edge { uint32_t mid, opposite; };
    std::vector<Ring> rings(original);
    std::unordered_map<uint64_t, Edge> edges;
    auto midpoint = [&](uint32_t a, uint32_t b, uint32_t c) {
        const uint64_t key = (uint64_t(std::min(a,b)) << 32) | std::max(a,b);
        auto [entry, inserted] = edges.try_emplace(key, Edge{uint32_t(mesh.vertices.size()), c});
        const auto [mid, opposite] = entry->second;
        if (inserted) {
            ++rings[a].neighbours;
            ++rings[b].neighbours;
            Point pos{}, normal{};
            for (int axis = 0; axis < 3; ++axis) {
                rings[a].sum[axis] += mesh.vertices[b][axis];
                rings[b].sum[axis] += mesh.vertices[a][axis];
                pos[axis] = (mesh.vertices[a][axis] + mesh.vertices[b][axis]) * .5f;
                normal[axis] = (mesh.normals[a][axis] + mesh.normals[b][axis]) * .5f;
            }
            mesh.vertices.push_back(pos);
            mesh.normals.push_back(normal);
            // Owner-local indices can be different on the two sides of a seam.
            mesh.styles.push_back(std::min(mesh.styles[a], mesh.styles[b]));
        } else if (detail[c] && detail[opposite]) {
            for (int axis = 0; axis < 3; ++axis) {
                float &v = mesh.vertices[mid][axis];
                v = .75f*v + .125f*(mesh.vertices[c][axis] + mesh.vertices[opposite][axis]);
            }
        }
        return mid;
    };
    split_edges(mesh, detail, midpoint, [&](uint32_t a, uint32_t b, uint32_t c) {
        ++rings[a].faces;
        ++rings[b].faces;
        ++rings[c].faces;
    });
    for (size_t i = 0; i < mesh.vertices.size(); ++i) {
        if (i < original) {
            if (!detail[i]) continue;
            const auto &ring = rings[i];
            if (ring.faces && ring.neighbours == ring.faces) {
                for (int axis = 0; axis < 3; ++axis) {
                    float &v = mesh.vertices[i][axis];
                    v += .375f * (ring.sum[axis] / ring.neighbours - v);
                }
            }
        }
        fit_density(grid, mesh.vertices[i], mesh.normals[i]);
    }
}
}
