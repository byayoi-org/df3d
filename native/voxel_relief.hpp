#pragma once

#include "voxel_wood.hpp"

namespace voxel {

// The first three bytes select the local tile, face and craft quality.
// The remainder is the low frequency band of Godot's actual art mask.
using Cut = std::array<uint8_t, 3 + 32 * 32>;

struct Relief {
    std::array<const Cut *, 5 * 256> faces{};

    struct Sample {
        const Cut *cut = nullptr;
        Point u{}, v{};
        float x = 0, y = 0;

        float height(float x, float y) const {
            if (x <= .02f || y <= .02f || x >= .98f || y >= .98f) return 0;
            x = x * 32 - .5f;
            y = y * 32 - .5f;
            const auto p = cut->data() + 3 + int(x) + 32 * int(y);
            const float a = std::lerp(p[0], p[1], x - int(x));
            const float b = std::lerp(p[32], p[33], x - int(x));
            return std::lerp(a, b, y - int(y)) * (.0065f + .0009f * (*cut)[2]) / 255;
        }
    };

    explicit Relief(const std::vector<Cut> &cuts) {
        for (const auto &cut : cuts) {
            if (cut[1] < 5) faces[cut[0] + 256 * cut[1]] = &cut;
        }
    }

    Sample sample(Point p, Point n) const {
        // Use the same face coordinates and inward offset as engrave_surface.
        int face = 0;
        Point u{1,0,0}, v{0,0,1};
        float x = p[0], z = p[2], tx = x, ty = z;
        if (n[1] > .65f) {
            if (std::abs(p[1]) >= .15f) return {};
        } else if (std::abs(n[1]) < .45f && p[1] >= 0 && p[1] <= .78f) {
            if (std::abs(n[0]) > std::abs(n[2])) {
                face = n[0] < 0 ? 1 : 2;
                x -= std::copysign(.16f,n[0]);
                u = {0,0,face == 1 ? 1.f : -1.f};
                tx = z * u[2];
            } else {
                face = n[2] < 0 ? 3 : 4;
                z -= std::copysign(.16f,n[2]);
                u = {face == 3 ? -1.f : 1.f,0,0};
                tx = x * u[0];
            }
            v = {0,-1.f/.62f,0};
            ty = 1 - (p[1]-.08f)/.62f;
        } else return {};
        if (x<0 || z<0 || x>=16 || z>=16) return {};
        const Cut *cut = faces[int(x) + 16 * int(z) + 256 * face];
        return {cut,u,v,tx-std::floor(tx),face ? ty : ty-std::floor(ty)};
    }

    void carve(Mesh &mesh) const {
        auto interior=[](Point p) {
            auto distance=[](float x){return std::abs(x-8.f*std::round(x/8.f));};
            return std::min(distance(p[0]),distance(p[2]))>.16f;
        };
        // Keep the mesh density bounded in a hall with many engraved floors.
        // Fine strokes and the distant surface continue to use the full atlas.
        for (int pass = 0; pass < 2; ++pass) {
            std::vector<uint8_t> marked(mesh.vertices.size());
            size_t count = 0;
            for (size_t i=0; i<marked.size(); ++i) {
                if (uint32_t(mesh.styles[i][3]) & mask_contact) continue;
                if (!interior(mesh.vertices[i])||!sample(mesh.vertices[i],mesh.normals[i]).cut) continue;
                marked[i] = 1;
                ++count;
            }
            if (!count || count > 10500) break;
            std::unordered_map<uint64_t,uint32_t> mids;
            auto midpoint = [&](uint32_t a,uint32_t b,uint32_t) {
                auto key = (uint64_t(std::min(a,b))<<32) | std::max(a,b);
                auto [it,inserted] = mids.try_emplace(key,uint32_t(mesh.vertices.size()));
                if (inserted) {
                    Point p{},n{};
                    for (int k=0;k<3;++k) {
                        p[k] = .5f*(mesh.vertices[a][k]+mesh.vertices[b][k]);
                        n[k] = mesh.normals[a][k]+mesh.normals[b][k];
                    }
                    const float length = std::hypot(n[0],n[1],n[2]);
                    if (length>0) for (auto &v : n) v /= length;
                    mesh.vertices.push_back(p);
                    mesh.normals.push_back(n);
                    mesh.styles.push_back(std::min(mesh.styles[a],mesh.styles[b]));
                }
                return it->second;
            };
            split_edges(mesh,marked,midpoint,[](uint32_t,uint32_t,uint32_t){});
        }
        for (size_t i=0;i<mesh.vertices.size();++i) {
            if (uint32_t(mesh.styles[i][3]) & mask_contact) continue;
            auto &p = mesh.vertices[i];
            auto &n = mesh.normals[i];
            const auto s = sample(p,n);
            if (!s.cut||!interior(p)) continue;
            constexpr float step = 1.f/32;
            const float depth = s.height(s.x,s.y);
            const float dx = (s.height(s.x+step,s.y)-s.height(s.x-step,s.y))/(2*step);
            const float dy = (s.height(s.x,s.y+step)-s.height(s.x,s.y-step))/(2*step);
            for (int k=0;k<3;++k) {
                p[k] -= depth * n[k];
                n[k] += dx*s.u[k] + dy*s.v[k];
            }
            const float len = std::hypot(n[0],n[1],n[2]);
            if (len>0) for (auto &v : n) v /= len;
        }
    }
};
}
