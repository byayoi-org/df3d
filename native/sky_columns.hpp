#pragma once
#include "scene.hpp"

namespace scene {
// Absolute DF coordinates. Only the incident faces of the local transport
// volume need long rays. Store reverse dependencies even at an unknown
// terminator: a later reveal can extend that ray by many more storeys.
struct SkyColumns {
    using Beam=std::array<float,4>;
    using Dir=std::array<float,3>;
    static constexpr int top=4096, side=7*64, count=2*top+2*side;
    struct Path {
        Beam value{};
        std::vector<Key> blocks;
        bool queued=false;
    };
    std::vector<Path> paths;
    std::vector<int> pending;
    Table<std::unordered_set<int>> users;
    Key origin{};
    Dir direction{};
    std::array<Buffer,7> masks;
    void clear() {
        paths.clear();users.clear();pending.clear();
    }
    void dirty(Key block) {
        auto it=users.find(block);
        if (it==users.end()) return;
        for (int i:it->second) {
            auto &p=paths[i];
            if (p.queued) continue;
            p.queued=true;
            p.value={};
            pending.push_back(i);
        }
    }
    void layout(Key base,Dir d) {
        float change=0;
        for (int i=0;i<3;++i) change+=(d[i]-direction[i])*(d[i]-direction[i]);
        bool rotate=change>1.f/(1024*1024)||d[0]*direction[0]<0||d[1]*direction[1]<0;
        if (origin==base&&!rotate&&!paths.empty()) return;
        if (rotate) {clear();direction=d;}
        Key shift{base.x-origin.x,base.y-origin.y,base.z-origin.z};
        origin=base;
        auto old=std::move(paths);
        paths.resize(count);
        pending.clear();
        users.clear();
        for (int i=0;i<count;++i) {
            auto &p=paths[i];
            int earlier=-1;
            if (i<2*top) {
                int u=(i&63)+shift.x,v=((i>>6)&63)+shift.y;
                if (!shift.z&&unsigned(u)<64&&unsigned(v)<64) earlier=(i/top)*top+u+64*v;
            } else {
                int face=(i-2*top)/side;
                int u=(i&63)+(face?shift.x:shift.y),v=((i-2*top)%side)/64+shift.z;
                if (!(face?shift.y:shift.x)&&unsigned(u)<64&&unsigned(v)<7)
                    earlier=2*top+face*side+u+64*v;
            }
            if (unsigned(earlier)<old.size()) p=std::move(old[earlier]);
            if (p.blocks.empty()||p.queued) {
                p.queued=true;p.blocks.clear();
                pending.push_back(i);
            } else for (auto b:p.blocks) users[b].insert(i);
        }
        auto priority=[](int i) {
            if (i>=2*top) return 2400;
            int x=(i&63)-32,y=((i>>6)&63)-32;
            return x*x+y*y+64*(1-i/top);
        };
        std::stable_sort(pending.begin(),pending.end(),[&](int a,int b){return priority(a)>priority(b);});
    }
    Beam trace(int index,const Table<Snapshot> &active,const Catalog &catalog,const Table<uint32_t> &fittings,int &work) {
        auto &path=paths[index];
        for (auto k:path.blocks) {
            auto it=users.find(k);
            if (it==users.end()) continue;
            it->second.erase(index);
            if (it->second.empty()) users.erase(it);
        }
        path.blocks.clear();path.queued=false;
        int axis=2;
        Key k=origin;
        if (index<2*top) {
            k.x+=index&63;k.y+=(index>>6)&63;k.z+=index<top?5:3;
        } else {
            axis=(index-2*top)/side;
            k.x+=axis?(index&63):(direction[0]>0?64:-1);
            k.y+=axis?(direction[1]>0?64:-1):(index&63);
            k.z+=((index-2*top)%side)/64-2;
        }
        Dir inv{},edge{},start{.5,.5,.5};
        start[axis]=direction[axis]>0?.0001f:.9999f;
        for (int i=0;i<3;++i) {
            inv[i]=1.f/std::max(1.e-9f,std::abs(direction[i]));
            edge[i]=inv[i]*(direction[i]>0?1-start[i]:start[i]);
        }
        Beam result{1,1,1,0};
        float entered=0;
        const Page *page=nullptr;
        while (true) {
            --work;
            auto b=k.block();
            if (path.blocks.empty()||path.blocks.back()!=b) {
                path.blocks.push_back(b);
                users[b].insert(index);
                auto it=active.find(b);
                if (it==active.end()) return {};
                page=it->second.get();
            }
            if (!page->known(k.cell())) return {};
            uint32_t c=page->cells[k.cell()];
            auto type=catalog.type(c);
            auto it=fittings.find(k);
            uint32_t f=it==fittings.end()?0:it->second;
            if (f&Shut||(!(type.access&Air)&&!(type.recipe&Woody))) return {};
            if (axis==2&&((type.form&&!(type.access&Shaft))||(f&Hatch))) return {};
            int next=edge[0]<edge[1]?(edge[0]<edge[2]?0:2):(edge[1]<edge[2]?1:2);
            float leave=edge[next];
            if ((f|type.access)&(Glass|Grille)) {
                int kind=f&Glass?(f&(1<<25)?6:0):f&Grille?(f>>8)&255:5;
                int normal=kind==3||kind==4?2:f&(1<<16)?0:1;
                float offset=normal==2?.04f:.5f;
                float t=edge[normal]-(direction[normal]>0?1-offset:offset)*inv[normal];
                if (t>=entered&&t<leave) {
                    auto coord=[&](int i){return float(direction[i]>0)+direction[i]*(t-edge[i]);};
                    float u=normal==0?1-coord(1):coord(0);
                    float v=normal==2?coord(1):coord(2)/(kind==5?1.f:.68f);
                    if (u<0||u>=1||v<0||v>=1) return {};
                    auto &mask=masks[kind];
                    float frac=mask[int(256*u)+256*int(256*v)]/255.f;
                    float half=kind==5?.36f:f&Glass?.15f:.04f;
                    float span=half*inv[normal];
                    float du=(normal==0?-direction[1]:direction[0])*span;
                    float dv=(normal==2?direction[1]:direction[2]/(kind==5?1.f:.68f))*span;
                    for (float sign:{-1.f,1.f}) {
                        auto x=u+du*sign,y=v+dv*sign;
                        if (x<0||x>=1||y<0||y>=1) return {};
                        frac=std::min(frac,mask[int(256*x)+256*int(256*y)]/255.f);
                    }
                    if (frac<=0) return {};
                    for (int j=0;j<3;++j) {
                        result[j]*=frac;
                        if (f&Glass) {
                            int scale=j==2?3:7;
                            float pigment=float((f>>(8+j*3))&scale)/scale;
                            result[j]*=std::pow(.574f+.3f*pigment,1.f/std::max(.3f,std::abs(direction[normal])));
                        }
                    }
                }
            }
            if (type.recipe&Woody) {
                float cover=std::exp(-.52f*(leave-entered));
                for (int i=0;i<3;++i) result[i]*=cover;
            } else if (c&(1u<<20)) {
                result[3]=std::max(.0001f,leave);
                return result;
            }
            entered=leave;axis=next;
            int sign=direction[axis]>0?1:-1;
            if (!axis) k.x+=sign;else if (axis==1) k.y+=sign;else k.z+=sign;
            edge[axis]+=inv[axis];
        }
    }
    Buffer advance(Input data,const Table<Snapshot> &active,const Catalog &catalog,const Table<uint32_t> &fittings) {
        auto key=take<Key>(data);
        auto d=take<Dir>(data);
        if (d[2]<=0) return {};
        bool same=!paths.empty()&&key==origin;
        layout(key,d);
        if (same&&pending.empty()) return {};
        int work=take<int>(data);
        while (!pending.empty()&&work>0) {
            int i=pending.back();
            pending.pop_back();
            paths[i].value=trace(i,active,catalog,fittings,work);
        }
        Buffer out;out.reserve(count*sizeof(Beam));
        for (auto &p:paths) put(out,p.value);
        return out;
    }
};
}
