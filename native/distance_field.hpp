#pragma once
#include "scene_jobs.hpp"
#include <bit>
#include <queue>

namespace scene {
// Keys in this field are rendering axes. Translate only at DF lookups.
struct DistanceBrick {
    Key key;
    int index,scale;
    uint64_t stamp;
    std::shared_ptr<const Catalog> catalog;
    Table<Snapshot> pages;
    Table<uint32_t> fixtures;
    using Box=std::array<float,6>;
    Table<std::vector<Box>> shapes;
    std::vector<uint16_t> planes;
    uint16_t aperture(Key k) const {
        auto it=pages.find(k.block());
        if (it==pages.end()||!it->second->known(k.cell())) return 0;
        auto cell=it->second->cells[k.cell()];
        auto type=catalog->type(cell);
        auto fixture=fixtures.find(k);
        uint32_t f=fixture==fixtures.end()?0:fixture->second;
        uint16_t v=1;
        if ((!(type.access&Air)&&!(type.recipe&Woody))||(f&Shut)) v|=2;
        if ((type.form && !(type.access&Shaft))||(f&Hatch)) v|=4;
        if (cell&(1<<20)) v|=8;
        if (f&Glass) v|=16|(f&0xff00)|((f&(1<<25))?32:0);
        else if (f&Grille) v|=32|(f&0xff00);
        else if (type.access&Grille) v|=32|(5<<8);
        if (f&(1<<16)) v|=64;
        if (type.recipe&Woody) v|=128;
        return v;
    }
    uint32_t page=0;
    std::vector<uint32_t> samples;
    struct Sample {
        float density=0;
        uint16_t material=0;
        bool known=false,sky=false,thin=false,organic=false;
    };
    Sample density(float x,float h,float z) const {
        Key k{int(std::floor(x)),int(std::floor(z)),int(std::floor(h+voxel::slab_depth))};
        auto it=pages.find(k.block());
        int i=k.cell();
        if (it==pages.end()||!it->second->known(i)) return {};
        auto &p=*it->second;
        auto cell=p.cells[i];
        auto type=catalog->type(cell);
        int form=type.form;
        auto fixture=fixtures.find(k);
        int flags=fixture==fixtures.end()?0:fixture->second;
        Sample s{0,uint16_t(p.materials[i]&4095),true,bool(cell&(1<<20)),bool(flags&(Glass|Grille)),false};
        float y=h-k.z;
        int u=std::clamp(int((x-k.x)*8),0,7),v=std::clamp(int((z-k.y)*8),0,7);
        int row=std::clamp(int(y*8),0,7);
        const auto &brush=catalog->brushes;
        if ((flags&Shut)||(y<0 && (flags&Hatch))) s.density=1;
        else if (y<0 && form && !(type.access&Shaft))
            s.density=form==voxel::built_slab?1.f:brush.soil[u+(y<-.125f?0:8)+16*v]/255.f;
        else if (form==2) s.density=type.recipe&Smooth?1.f:brush.rock[u+row*8+v*64]/255.f;
        else if (form==3) {
            int side=0,best=-1;
            for (int j=0;j<4;++j) {
                auto a=k+steps[j];
                auto next=pages.find(a.block());
                if (next==pages.end()||!next->second->known(a.cell())) continue;
                auto c=next->second->cells[a.cell()];
                int score=int(!(catalog->type(c).access&Air)&&bool(c&65535))*2;
                ++a.z;
                auto above=pages.find(a.block());
                if (above!=pages.end()&&above->second->known(a.cell())) score+=bool(above->second->cells[a.cell()]&65535);
                if (score>best) {best=score;side=j;}
            }
            int ru[]={u,7-v,7-u,v},rv[]={v,u,7-v,7-u};
            s.density=brush.ramp[ru[side]+row*8+rv[side]*64]/255.f;
        } else if (form==10||form==11) s.density=brush.stones[form-10][u+row*8+v*64]/255.f;
        else if (type.recipe&Woody) {
            s.organic=true;
            s.density=(type.access&Air)?.12f:float(std::hypot(x-k.x-.5f,z-k.y-.5f)<.185f);
        } else if (!(type.access&Air)) s.density=1;
        if (auto boxes=shapes.find(k);boxes!=shapes.end()&&!(flags&(Glass|Grille|Leaf))) {
            for (auto &b:boxes->second)
                if (x>=b[0]&&x<=b[3]&&h>=b[1]&&h<=b[4]&&z>=b[2]&&z<=b[5]) {
                    s.density=1; break;
                }
        }
        return s;
    }
    // Half distances are finite, signed and clamped to the guarded brick.
    static uint16_t half(float v) {
        uint32_t bits=std::bit_cast<uint32_t>(std::abs(v));
        return uint16_t((v<0?0x8000:0)|(bits<0x38800000u?0:((bits-0x38000000u+4096u)>>13)));
    }
    void build() {
        using voxel::Point;
        float pitch=scale/8.f;
        std::array<Sample,1000> field{};
        int known=0,solid=0,sky=0;
        bool special=false;
        for (int i=0;i<1000;i++) {
            float x=key.x*scale+(i%10-.5f)*pitch;
            float y=key.y*scale+(i/10%10-.5f)*pitch;
            float z=key.z*scale+(i/100-.5f)*pitch;
            auto &s=field[i];
            s=density(x,y,z);
            // Conservative coarse coverage of thin storeys and openings.
            if (scale==16&&s.known) for (int j=0;j<8;++j) {
                auto a=density(x+((j&1)?.5f:-.5f),y+((j&2)?.5f:-.5f),z+((j&4)?.5f:-.5f));
                if (!a.known) {s={};break;}
                if (a.density>s.density) {s.density=a.density;s.material=a.material;}
                s.sky&=a.sky;s.thin|=a.thin;s.organic|=a.organic;
            }
            if (!s.known) continue;
            ++known;solid+=s.density>=.5f; sky+=s.sky;
            special|=s.thin||s.organic;
        }
        if (!known) return;
        // A two-tile sample cannot encode a stair, a thin floor or a
        // closed leaf. Keep exact DF cells for analytical traversal.
        planes.resize(std::max(8,scale*scale*scale));
        int uniform=-1;
        for (int h=0;h<scale;++h) for (int z=0;z<scale;++z) for (int x=0;x<scale;++x) {
            uint16_t v=aperture({key.x*scale+x,key.z*scale+z,key.y*scale+h});
            planes[x+scale*(z+scale*h)]=v;
            if (uniform==-1) uniform=v;
            else if (uniform!=v) uniform=-2;
        }
        if (known==1000 && !special && (uniform==1||uniform==9||uniform==7)) {
            planes.clear();
            if (solid==1000 && uniform==7) {page=2;return;}
            if (!solid && (uniform==1||uniform==9) && (sky==0||sky==1000)) {page=sky?3:1;return;}
            planes.assign(std::max(8,scale*scale*scale),uint16_t(uniform));
        }
        std::array<float,1000> dist;
        dist.fill(16.f);
        std::array<Point,1000> seeds{};
        std::array<uint16_t,1000> materials{};
        constexpr int stride[]={1,10,100};
        for (int i=0;i<1000;++i) {
            auto &s=field[i];
            materials[i]=s.material;
            if (!s.known) continue;
            for (int a=0;a<3;++a) for (int sign:{-1,1}) {
                if ((i/stride[a])%10==(sign<0?0:9)) continue;
                int j=i+stride[a]*sign;
                auto &n=field[j];
                if (n.known && ((n.density>=.5f)==(s.density>=.5f))) continue;
                float t=n.known?(.5f-s.density)/(n.density-s.density):.5f;
                if (t*t>=dist[i]) continue;
                dist[i]=t*t; seeds[i]={}; seeds[i][a]=sign*t;
                materials[i]=s.density>=.5f?s.material:n.material;
            }
        }
        // Vector distance transform. Propagate the nearest zero crossing,
        // never the density itself. The halo is shared by successive bricks.
        for (int sweep=0;sweep<4;++sweep) {
            int sign=sweep%2?1:-1;
            for (int n=0;n<1000;++n) {
                int i=sign<0?n:999-n;
                if (!field[i].known) continue;
                for (int a=0;a<3;++a) {
                    if ((i/stride[a])%10==(sign<0?0:9)) continue;
                    int j=i+stride[a]*sign;
                    if (dist[j]>=dist[i]) continue;
                    auto v=seeds[j];v[a]+=sign;
                    float sq=voxel::dot3(v,v);
                    if (sq<dist[i]) {dist[i]=sq;seeds[i]=v;materials[i]=materials[j];}
                }
            }
        }
        samples.resize(1000);
        for (int i=0;i<1000;++i) {
            auto &s=field[i];
            if (!s.known) continue;
            float d=std::sqrt(dist[i])*pitch*(s.density>=.5f?-1.f:1.f);
            uint32_t flags=1+2*s.sky+4*s.thin+8*s.organic;
            samples[i]=half(d)|(uint32_t(materials[i])<<16)|(flags<<28);
        }
        page=4;
    }
};

struct DistanceField {
    using Brick=DistanceBrick;
    struct Inbox {std::mutex lock;std::vector<Brick> results;};
    std::shared_ptr<Inbox> inbox=std::make_shared<Inbox>();
    struct Entry {Key k{};uint64_t stamp=0;bool scheduled=false;};
    struct Request {
        int cost,index;
        uint64_t stamp;
        bool operator<(const Request &b) const {return std::tie(cost,index)>std::tie(b.cost,b.index);}
    };
    std::array<Entry,6144> table{};
    std::array<Key,3> centers{};
    std::priority_queue<Request> pending;
    std::vector<int> invalid;
    std::deque<Brick> prepared;
    Table<uint32_t> fittings;
    Table<Table<std::vector<Brick::Box>>> hosts;
    int running=0;
    void occupy(Input data) {
        Key owner=take<Key>(data);
        auto prior=hosts.find(owner);
        if (prior!=hosts.end()) {
            for (auto &[p,boxes]:prior->second) dirty(p,p);
            hosts.erase(prior);
        }
        if (data.empty()) return;
        auto &slots=hosts[owner];
        while (!data.empty()) {
            auto b=take<Brick::Box>(data);
            for (int z=int(floor(b[1]));z<=int(floor(b[4]));++z)
                for (int y=int(floor(b[2]));y<=int(floor(b[5]));++y)
                    for (int x=int(floor(b[0]));x<=int(floor(b[3]));++x)
                        slots[{x,y,z}].push_back(b);
        }
        for (auto &[p,boxes]:slots) dirty(p,p);
    }
    uint64_t sequence=0;
    static int slot(Key k,int level) {return level*2048+(k.x&15)+16*(k.y&7)+128*(k.z&15);}
    static int scale(int level) {return 1<<(2*level);}
    void request(int index,Key k,bool urgent) {
        auto &entry=table[index];
        auto c=centers[index/2048];
        int cost=(k.x-c.x)*(k.x-c.x)+(k.z-c.z)*(k.z-c.z)+2*(k.y-c.y)*(k.y-c.y);
        if (entry.stamp&&!entry.scheduled) invalid.push_back(index);
        entry={k,++sequence,true};
        pending.push({cost+index/128-(urgent?128:0),index,sequence});
    }
    void relocate(Key eye) {
        for (int l=0;l<3;++l) {
            Key c{eye.x>>(2*l),eye.y>>(2*l),eye.z>>(2*l)};
            if (table[2048*l].stamp&&centers[l]==c) continue;
            centers[l]=c;
            for (int z=-8;z<8;++z) for (int y=-4;y<4;++y) for (int x=-8;x<8;++x) {
                auto k=c+Key{x,y,z};
                int i=slot(k,l);
                if (!table[i].stamp||table[i].k!=k) request(i,k,false);
            }
        }
    }
    void dirty(Key lo,Key hi) {
        if (!sequence) return;
        for (int l=0;l<3;++l) {
            int shift=2*l;
            auto c=centers[l];
            for (int z=std::max(c.z-8,(lo.y>>shift)-1);z<=std::min(c.z+7,(hi.y>>shift)+1);++z)
            for (int y=std::max(c.y-4,(lo.z>>shift)-1);y<=std::min(c.y+3,(hi.z>>shift)+1);++y)
            for (int x=std::max(c.x-8,(lo.x>>shift)-1);x<=std::min(c.x+7,(hi.x>>shift)+1);++x) {
                Key k{x,y,z};int i=slot(k,l);
                // A queued request has not captured its source pages yet.
                if (!table[i].scheduled) request(i,k,true);
            }
        }
    }
    Buffer advance(Input data,Workers &workers,const Table<Snapshot> &active,
                   std::shared_ptr<const Catalog> catalog) {
        auto eye=take<Key>(data);
        int allowance=take<int>(data);
        relocate(eye);
        {
            std::lock_guard guard(inbox->lock);
            for (auto &b:inbox->results) {
                --running;
                if (table[b.index].stamp==b.stamp) prepared.push_back(std::move(b));
            }
            inbox->results.clear();
        }
        Buffer out;
        for (int i:invalid) {put(out,i);put(out,Key{});put(out,uint32_t(0));}
        invalid.clear();
        while (!prepared.empty()) {
            auto &b=prepared.front();
            if (table[b.index].stamp==b.stamp) {
                int size=20+int(b.samples.size())*4+int(b.planes.size())*2;
                if (size>allowance) break;
                allowance-=size;
                put(out,b.index);put(out,b.key);put(out,b.page);append(out,b.samples);append(out,b.planes);
            }
            prepared.pop_front();
        }
        int attempts=128;
        while (!pending.empty()&&running+int(prepared.size())<96&&attempts-->0) {
            auto r=pending.top();pending.pop();
            auto &e=table[r.index];
            if (e.stamp!=r.stamp) continue;
            e.scheduled=false;
            Brick b{};
            b.index=r.index;b.key=e.k;b.stamp=e.stamp;b.catalog=catalog;b.scale=scale(r.index/2048);
            auto [x,y,z]=e.k;
            int w=b.scale;
            Key lo{w*x-2,w*z-2,w*y-2},hi{w*(x+1)+2,w*(z+1)+2,w*(y+1)+2};
            for (int h=lo.z;h<=hi.z;++h)
                for (int v=lo.y>>4;v<=(hi.y>>4);++v)
                    for (int u=lo.x>>4;u<=(hi.x>>4);++u) {
                        Key key{u,v,h};
                        if (auto it=active.find(key);it!=active.end()) b.pages.emplace(key,it->second);
                    }
            if (b.pages.empty()) continue;
            for (auto &[k,value]:fittings) {
                if (k.x>=lo.x&&k.y>=lo.y&&k.z>=lo.z&&k.x<=hi.x&&k.y<=hi.y&&k.z<=hi.z)
                    b.fixtures.emplace(k,value);
            }
            if (w<=4) {
                for (int j=lo.z-1;j<=hi.z;++j) for(int v=(lo.y>>3)-1;v<=(hi.y>>3)+1;++v)
                    for (int u=(lo.x>>3)-1;u<=(hi.x>>3)+1;++u) {
                        auto it=hosts.find({u,v,j});
                        if (it==hosts.end()) continue;
                        for (auto &[k,items]:it->second) {
                            if (k.x<lo.x||k.y<lo.y||k.z<lo.z||k.x>hi.x||k.y>hi.y||k.z>hi.z) continue;
                            auto &row=b.shapes[k];
                            row.insert(row.end(),items.begin(),items.end());
                        }
                    }
            }
            ++running;
            workers.background([b=std::move(b),target=inbox]() mutable {
                b.build();
                b.pages.clear();b.fixtures.clear();b.shapes.clear();
                std::lock_guard guard(target->lock);
                target->results.push_back(std::move(b));
            });
        }
        return out;
    }
};
}
