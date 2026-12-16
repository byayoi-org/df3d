#pragma once
#include "voxel_relief.hpp"
#include "surface_lod.hpp"

namespace voxel {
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
constexpr int hidden_cell = 128; // Local to the job. No shape or material from DF.
constexpr float slab_depth = .24f; // Terrain.SLAB_DEPTH and the visibility boundary.
constexpr bool is_tree(int shape) { return shape >= stem && shape <= branch; }
constexpr bool is_cap(int shape) { return shape >= cap_wall && shape <= cap_floor; }
constexpr uint32_t grass_soil = 2 | (1 << 5);
constexpr uint32_t bark = 15 | (15 << 5);
constexpr uint32_t mask_rock = 0 | (9 << 5); // ROCK / CAVE, as in unexplored.gd

// The roof is cut from below. A polished floor on the storey above
// must not polish the underside, or stamp its pavers on the ceiling.
static bool cut_roof(const Stack &tiles, int index) {
    if (index < area) return false;
    const auto &tile = tiles[index];
    const int shape = tile[0]&15, cap = tile[1]&31;
    if ((shape != 1 && shape != 2) || (cap != 0 && cap != 9 && cap != 20)) return false;
    const int below = tiles[index-area][0];
    return below == built_slab || ((below&15) == 1 && (below&48));
}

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
        // The owner-aware halo already includes both sides of the seam.
        return tiles[index][3] & 15;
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
        if (shape == branch) return ((fungus(tile) ? .63f : .71f) + variation) * scale;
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

// Each solid sample owns its surface-net faces. The halo is read-only.
// Evaluate finish at the same inward position for both owners of a seam.
inline void finish_surface(Mesh &mesh, const Stack &tiles) {
    for (size_t v=0;v<mesh.vertices.size();++v) {
        const auto &p=mesh.vertices[v];
        const auto &n=mesh.normals[v];
        auto &attr=mesh.styles[v];
        int x=std::clamp(int(std::floor(p[0]-.075f*n[0]))+1,0,17);
        int z=std::clamp(int(std::floor(p[2]-.075f*n[2]))+1,0,17);
        int y=std::clamp(int(std::floor(p[1]-.075f*n[1]+.25f))+1,0,2);
        int index=x+18*z+area*y;
        const auto &tile=tiles[index];
        if ((uint32_t(attr[3]) & mask_contact) && n[1]<-.7f) {
            attr={float(mask_rock),0,0,float(mask_contact|(1u<<16))};
        } else if (tile[0]!=hidden_cell&&(tile[0]&15)<=6) {
            int finish=n[1]<-.5f&&cut_roof(tiles,index)?1:tile[0]>>4;
            attr[3]+=float(finish*65536u);
        }
    }
}

// A compact-support interpolant keeps the highest octave below the
// subdivision Nyquist frequency. All lattice indices are absolute.
inline float strata(float u,float v,float h,uint32_t salt) {
    auto ease=[](float f){return f*f*(3-2*f);};
    int x=int(std::floor(u)),y=int(std::floor(v)),z=int(std::floor(h));
    auto value=[&](int i,int j,int k) {
        uint32_t a=salt^uint32_t(i)*0x9e3779b9u^uint32_t(j)*0x85ebca6bu^uint32_t(k)*0xc2b2ae35u;
        a=(a^(a>>16))*0x7feb352du;a=(a^(a>>15))*0x846ca68bu;
        return float(a^(a>>16))*(2.f/4294967295.f)-1.f;
    };
    auto line=[&](int j,int k){return std::lerp(value(x,j,k),value(x+1,j,k),ease(u-x));};
    auto plane=[&](int k){return std::lerp(line(y,k),line(y+1,k),ease(v-y));};
    return std::lerp(plane(z),plane(z+1),ease(h-z));
}

struct Bedding {
    Point direction{};
    float strength=0;
    uint32_t lithology=0;
    void fit(const Stack &tiles,int index) {
        const auto tile=tiles[index];
        lithology=(tile[1]<<16)|(tile[2]<<8)|tile[3];
        float xx=0,xz=0,zz=0;
        int count=0;
        strength=1;
        for (int z=-1;z<=1;++z) for (int x=-1;x<=1;++x) {
            auto other=tiles[index+x+18*z];
            if ((other[0]&15)!=2 || (other[0]&48)) {
                if (other[0]==hidden_cell||(other[0]&15)>=3) strength=0;
                continue;
            }
            if (other[1]!=tile[1]||other[2]!=tile[2]||other[3]!=tile[3]) continue;
            xx+=x*x;xz+=x*z;zz+=z*z;++count;
        }
        if (count>2&&std::abs(xx-zz)+std::abs(xz)>0) {
            float a=.5f*std::atan2(2*xz,xx-zz);
            direction={std::cos(a),0,std::sin(a)};
        }
    }
    float displacement(float x,float y,float z,int pass) const {
        float along=x*direction[0]+z*direction[2];
        float seam=y+.07f*along+.055f*strata(x*.53f,z*.53f,y,lithology);
        float beds=strata(x*1.6f,z*1.6f,seam*(pass?13.f:6.f),lithology);
        float joints=strata((x+.37f*z)*(pass?11.f:5.f),z*3.f,y*1.7f,lithology+73);
        return strength*(pass?.007f:.016f)*(.63f*beds+.37f*joints);
    }
};

// Detail remains inside one tile and never displaces the attachment
// curves of adjacent pages, dressed openings, floor supports or ramps.
inline void refine_rock(Mesh &mesh,const Stack &tiles,Coord origin,int levels) {
    if (levels<=0) return;
    std::array<Bedding,area> beds{};
    for (int j=1;j<=16;++j) for (int i=1;i<=16;++i)
        beds[i+j*18].fit(tiles,area+i+j*18);
    for (int pass=0;pass<levels;++pass) {
        std::vector<uint8_t> marked(mesh.vertices.size());
        std::vector<float> crease(marked.size());
        for (size_t i=0;i<mesh.indices.size();i+=3) for (int j=0;j<3;++j) {
            auto a=mesh.indices[i+j],b=mesh.indices[i+(j+1)%3];
            auto &u=mesh.normals[a],&v=mesh.normals[b];
            float error=1.f-u[0]*v[0]-u[1]*v[1]-u[2]*v[2];
            crease[a]=std::max(crease[a],error);
            crease[b]=std::max(crease[b],error);
        }
        bool any=false;
        for (size_t i=0;i<marked.size();++i) {
            auto p=mesh.vertices[i],n=mesh.normals[i];
            if (p[0]<.18f||p[0]>15.82f||p[2]<.18f||p[2]>15.82f||
                std::abs(p[0]-8)<.18f||std::abs(p[2]-8)<.18f||p[1]<.09f||p[1]>.91f||
                std::abs(n[1])>.83f||crease[i]<(pass?.068f:.012f)) continue;
            int x=1+int(p[0]-.09f*n[0]),z=1+int(p[2]-.09f*n[2]);
            auto tile=tiles[area+x+18*z];
            if ((tile[0]&63)!=2 || (tile[2]&31)>9) continue;
            const auto &style=mesh.styles[i];
            if (style[3]!=0 || uint32_t(style[0])&stone_detail) continue;
            marked[i]=1;
            any=true;
        }
        if (!any) break;
        std::unordered_map<uint64_t,uint32_t> split;
        auto mid=[&](uint32_t a,uint32_t b,uint32_t) {
            uint64_t key=(uint64_t(std::min(a,b))<<32)|std::max(a,b);
            auto [it,fresh]=split.try_emplace(key,uint32_t(mesh.vertices.size()));
            if (fresh) {
                Point p{},n{};
                float length=0;
                for (int j=0;j<3;++j) {
                    p[j]=(mesh.vertices[a][j]+mesh.vertices[b][j])*.5f;
                    n[j]=mesh.normals[a][j]+mesh.normals[b][j];
                    length+=n[j]*n[j];
                }
                length=std::sqrt(std::max(1e-9f,length));
                float u=p[0]+origin[0],v=p[2]+origin[2],y=p[1]+origin[1];
                auto left=mesh.styles[a],right=mesh.styles[b];
                if (right<left) std::swap(left,right);
                int x=std::clamp(int(p[0]-.09f*n[0]/length),0,15);
                int z=std::clamp(int(p[2]-.09f*n[2]/length),0,15);
                auto &bed=beds[1+x+18*(1+z)];
                float rim=std::min({p[1]-.04f,.96f-p[1],std::abs(p[0]-std::round(p[0]/8)*8),
                                    std::abs(p[2]-std::round(p[2]/8)*8)});
                float weight=std::clamp(rim*6.f,0.f,1.f);
                weight*=weight*(3-2*weight);
                float depth=weight*bed.displacement(u,y,v,pass);
                Point slope{};
                for (int j=0;j<3;++j) {
                    n[j]/=length;
                    p[j]+=n[j]*depth;
                    slope[j]=(weight*bed.displacement(u+.01f*(j==0),y+.01f*(j==1),v+.01f*(j==2),pass)-depth)*100.f;
                }
                float along=dot3(slope,n);
                for (int j=0;j<3;++j) n[j]+=along*n[j]-slope[j];
                n=unit3(n);
                mesh.vertices.push_back(p);
                mesh.normals.push_back(n);
                // Both endpoints are pure. Keep both original recipes at a
                // geological seam instead of biasing it toward the smaller ID.
                if (left[0]!=right[0]) {left[1]=right[0]; left[3]=128.f;}
                mesh.styles.push_back(left);
            }
            return it->second;
        };
        split_edges(mesh,marked,mid,[](uint32_t,uint32_t,uint32_t){});
    }
}

struct Brushes {
    std::array<uint8_t, 128> soil;
    std::array<uint8_t, 512> rock, ramp;
    std::array<std::array<uint8_t, 512>, 2> stones;

    Mesh build(const Stack &tiles,const std::vector<Cut> &cuts,Coord origin,int levels,int page,const Elevation &height) const {
        const int east0=8*(page&1),south0=8*(page>>1);
        // Neighbours shape the seam but cannot own a face on this page.
        // Construction-only and leaf-only pages still publish their fittings.
        bool occupied=false;
        for (int y=south0+1;y<=south0+8&&!occupied;++y) for (int x=east0+1;x<=east0+8;++x) {
            const auto form=tiles[area+18*y+x][0]&15;
            if (form && form!=built_slab) {occupied=true;break;}
        }
        if (!occupied) return {};
        Grid grid({64, 10, 64});
        grid.styles.resize(grid.samples.size());
        grid.owned.resize(grid.samples.size());
        std::vector<Wood> wood(3 * area);
        bool has_details = false;
        for (int i = 0; i < 3 * area; ++i) {
            if (i%18<east0||i%18>east0+9||i/18%18<south0||i/18%18>south0+9) continue;
            const auto &entry = tiles[i];
            if (!entry[0] || entry[0] == built_slab || entry[0] == hidden_cell) continue;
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
                const int east = col + 8*(east0+1) - halo, south = depth + 8*(south0+1) - halo;
                const int local_x = east % 8, local_z = south % 8;
                const int rotated_x[] = {local_x, 7 - local_z, 7 - local_x, local_z};
                const int rotated_z[] = {local_z, local_x, 7 - local_z, 7 - local_x};
                // The 2-sample slab and 8-sample wall have an 8-sample pitch.
                // Merge by maximum density; on a tie the upper slab owns the sample.
                for (int level = -1; level <= 1; ++level) {
                    const int index = (level + 1) * area + east / 8 + south / 8 * 18;
                    const auto &tile = tiles[index];
                    if (tile[0] == hidden_cell) {
                        // The mask spans exactly one storey. It also supersedes
                        // the two overlapping rows of a wall from below.
                        const int bottom = halo + 8 * level;
                        for (int y = std::max(0,bottom); y < std::min(bottom+8,grid.size[1]); ++y) {
                            const auto i = grid.at(col,y,depth);
                            grid.samples[i] = mask_sample;
                            grid.owned[i] = 0;
                        }
                        continue;
                    }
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
                        else if (row == 0 && cut_roof(tiles,index)) {
                            // Broad overlapping pick sweeps, registered to world
                            // samples so that neighbouring slabs share the halo.
                            const float u = (origin[0]+east0)*8 + col - halo;
                            const float v = (origin[2]+south0)*8 + depth - halo;
                            const float sweep = std::sin(.41f*u+.23f*v+std::sin(.54f*v));
                            const float cuts = std::cos(1.76f*v-.37f*u+.7f*sweep);
                            density = uint8_t(213.f + 23.f*sweep + 16.f*cuts);
                        }
                        else if (row == 1 && shape == 1 && (tile[0]&48)) {
                            // Keep the bearing plane at the DF walking height.
                            density = 255;
                        }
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
        for (size_t i=0; i<mesh.vertices.size(); ++i) {
            auto &point = mesh.vertices[i];
            point[0]+=east0*8; point[2]+=south0*8;
            auto &n = mesh.normals[i];
            const bool pinned = uint32_t(mesh.styles[i][3]) & mask_contact;
            if (pinned) {
                // In sample space the dual cell is centred on an integer.
                // Only snap axes crossing a tile plane, including both at
                // a corner. The mask starts at -.24 rather than -2/8.
                for (int axis=0; axis<3; ++axis) {
                    const int plane = int(std::round(point[axis]));
                    if (plane%8 != 0) continue;
                    point[axis] = float(plane);
                    if (axis == 1) {
                        point[1] += 2 - 8*slab_depth;
                        if (n[1] < -.7f) n = {0,-1,0};
                    }
                }
            }
            point = {point[0] / 8, (point[1] - 2) / 8, point[2] / 8};
            // A thin slab's lower samples also influence its surface net
            // above. Fit the bearing face independently before carving art.
            const int level = point[1] > .5f ? 1 : 0;
            if (pinned || n[1] <= .94f || std::abs(point[1]-level) > .024f) continue;
            const int x = 1+int(std::floor(point[0]-.075f*n[0]));
            const int z = 1+int(std::floor(point[2]-.075f*n[2]));
            const auto &tile = tiles[area*(1+level)+x+18*z];
            const int cap = tile[1]&31;
            if ((tile[0]&15) != 1 || !(tile[0]&48) || (cap!=0 && cap!=9 && cap!=20)) continue;
            const float blend = std::min(1.f,(n[1]-.94f)*25.f);
            float y=0, nx=0, nz=0;
            if (tile[0]&16) {
                // Shallow scallops share world phase across page boundaries.
                // The deepest point stays within the furniture foot inset.
                float u = origin[0]+point[0], v = origin[2]+point[2];
                float a = 9.f*u+5.f*v, b = 17.f*v-3.f*u;
                float s = 1.f+std::sin(a), t = 1.f+std::cos(b);
                y = -.0008f*s*t;
                nx = .0008f*(9.f*std::cos(a)*t+3.f*s*std::sin(b));
                nz = .0008f*(5.f*std::cos(a)*t-17.f*s*std::sin(b));
            }
            point[1] += (level+y-point[1])*blend;
            n[0] += (nx-n[0])*blend;
            n[2] += (nz-n[2])*blend;
            n[1] = std::sqrt(std::max(0.f,1.f-n[0]*n[0]-n[2]*n[2]));
        }
        refine_rock(mesh,tiles,origin,levels);
        if (levels>=0&&!cuts.empty()) Relief(cuts).carve(mesh);
        finish_surface(mesh,tiles);
        height.apply(mesh,origin);
        for (auto &p:mesh.vertices) for (auto &c:p) c=std::round(c*32768.f)/32768.f;
        return mesh;
    }
};

}
