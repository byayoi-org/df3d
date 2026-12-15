#pragma once
#include "scene.hpp"

namespace scene {
using Set=std::unordered_set<Key,Hash>;
struct Window {
    float l=-1,b=-1,r=1,t=1;
    bool contains(Window w) const {return l<=w.l && b<=w.b && r>=w.r && t>=w.t;}
    bool valid() const {return l<r&&b<t;}
    Window overlap(Window w) const {return {std::max(l,w.l),std::max(b,w.b),std::min(r,w.r),std::min(t,w.t)};}
    Window merge(Window w) const {return {std::min(l,w.l),std::min(b,w.b),std::max(r,w.r),std::max(t,w.t)};}
};
struct Projection {
    std::array<float,16> m;
    Window project(Key p,Key size) const {
        Window out{2,2,-2,-2};
        int behind=0;
        for (int i=0;i<8;++i) {
            double x=p.x+((i&1)?size.x:0), y=p.z+((i&2)?size.z:0), z=p.y+((i&4)?size.y:0);
            auto row=[&](int n){return x*m[n]+y*m[4+n]+z*m[8+n]+m[12+n];};
            double w=row(3);
            if (w<.001) {++behind; continue;}
            float u=float(row(0)/w),v=float(row(1)/w);
            out=out.merge({u-.004f,v-.004f,u+.004f,v+.004f});
        }
        if (behind==8) return {1,1,-1,-1};
        return behind?Window{}:out;
    }
};
struct Portal {
    Key to,corner,size;
    float light,area;
    bool passable;
};
struct Room {
    Key origin,size;
    uint8_t flags;
    bool linked=false;
    std::vector<Portal> exits;
};
struct RegionPage {
    std::array<uint8_t,64> source{},label{};
    std::vector<Room> regions;
    RegionPage() {label.fill(255);}
    void build(Key key,const Table<uint8_t> &objects) {
        label.fill(255); regions.clear();
        std::array<uint8_t,64> cells=source;
        for (int i=0;i<64;++i) {
            Key p{8*key.x+(i&7),8*key.y+(i>>3),key.z};
            auto it=objects.find(p);
            if (it==objects.end()||!cells[i]) continue;
            if (it->second&Hatch) cells[i]&=~Shaft;
            else cells[i]|=it->second;
        }
        // Convex subregions end at an aperture, change of medium or page.
        for (int i=0;i<64;++i) {
            uint8_t flags=cells[i];
            if (!flags||(flags&Shut)||label[i]!=255) continue;
            int x=i&7,y=i>>3,w=1,h=1;
            auto equal=[&](int n){return cells[n]==flags && label[n]==255;};
            while (x+w<8 && equal(i+w)) ++w;
            while (y+h<8) {
                int j=0;
                while (j<w && equal(i+8*h+j)) ++j;
                if (j!=w) break;
                ++h;
            }
            for (int v=0;v<h;++v) for (int u=0;u<w;++u) label[i+v*8+u]=uint8_t(regions.size());
            regions.push_back({{key.x*8+x,key.y*8+y,key.z},{w,h,1},flags,false,{}});
        }
    }
};

struct Space {
    Table<RegionPage> pages;
    Table<uint8_t> objects;
    Table<uint32_t> costs;
    // Each occupied child is one bit in its parent. Empty ancestors are
    // removed immediately, while the storey key stays intact at all levels.
    static constexpr int height=12;
    std::array<Table<uint8_t>,height> branches;
    static Key parent(Key k) {return {k.x>>1,k.y>>1,k.z};}
    void place(Key k,bool present) {
        for (auto &level:branches) {
            uint8_t bit=1u<<((k.x&1)+2*(k.y&1));
            k=parent(k);
            if (present) {
                auto &mask=level[k];
                bool occupied=mask!=0;
                mask|=bit;
                if (occupied) break;
            } else {
                auto it=level.find(k);
                if (it==level.end()) break;
                it->second&=~bit;
                if (it->second) break;
                level.erase(it);
            }
        }
    }
    Set relabel;
    Table<int> cool;
    Set fine;
    Table<int> refinement,relax;
    Set visible;
    Key center{};
    bool inside=false;

    void apply(const Change &change,const Catalog &catalog) {
        auto k=change.key;
        auto &ptr=change.data;
        if (!ptr||!(ptr->flags&2)) {
            if (costs.erase(k)) place(k,false);
        } else {
            if (!costs.contains(k)) place(k,true);
            costs[k]=0;
            for (auto cost:ptr->cost) costs[k]+=cost;
        }
        for (int q=0;q<4;++q) {
            Key p{2*k.x+(q&1),2*k.y+(q>>1),k.z};
            if (!ptr) {pages.erase(p); relabel.insert(p); continue;}
            if (!(change.dirty&(1<<q))&&pages.contains(p)) continue;
            std::array<uint8_t,64> cells{};
            for (int i=0;i<64;++i) {
                int j=(q&1)*8+(q>>1)*128+(i&7)+16*(i>>3);
                if (!ptr->known(j)) continue;
                uint32_t raw=ptr->cells[j];
                auto access=catalog.type(raw).access;
                if (access) cells[i]=access|((raw&(1<<20))?Sky:0);
            }
            auto &page=pages[p];
            if (page.source!=cells) {page.source=cells; relabel.insert(p);}
        }
    }
    void fixtures(Input data) {
        while (!data.empty()) {
            auto p=take<Key>(data); int value=take<int>(data);
            if (!value) objects.erase(p); else objects[p]=value;
            relabel.insert(p.page());
        }
    }
    void flush() {
        for (Key k:relabel) {
            if (auto it=pages.find(k);it!=pages.end()) it->second.build(k,objects);
            for (auto d:steps) if (auto it=pages.find(k+d);it!=pages.end())
                for (auto &r:it->second.regions) r.linked=false;
        }
        relabel.clear();
    }
    Room *at(Key p) {
        auto it=pages.find(p.page());
        if (it==pages.end()) return nullptr;
        auto label=it->second.label[p.local()];
        return label>=it->second.regions.size()?nullptr:&it->second.regions[label];
    }
    const std::vector<Portal> &edges(Room &a) {
        if (a.linked) return a.exits;
        a.linked=true; a.exits.clear();
        for (auto d:steps) {
            if (d.z<0&&!(a.flags&Shaft)) continue;
            std::array<Room *,64> neighbours{};
            int width=d.x?a.size.y:a.size.x, height=d.z?a.size.y:1;
            Key base=a.origin+Key{d.x>0?a.size.x-1:0,d.y>0?a.size.y-1:0,0};
            auto corner=[&](int x,int y){return base+Key{d.x?0:x,d.x?x:y,0};};
            for (int y=0;y<height;++y) for (int x=0;x<width;++x) {
                Room *b=at(corner(x,y)+d);
                if (b && (!d.z||d.z<0||(b->flags&Shaft))) neighbours[y*8+x]=b;
            }
            for (int y=0;y<height;++y) for (int x=0;x<width;++x) {
                Room *b=neighbours[y*8+x];
                if (!b) continue;
                int w=1,h=1;
                while (x+w<width&&neighbours[y*8+x+w]==b) ++w;
                while (y+h<height) {
                    int u=0;
                    while (u<w&&neighbours[(y+h)*8+x+u]==b) ++u;
                    if (u<w) break;
                    ++h;
                }
                for (int v=0;v<h;++v) for (int u=0;u<w;++u) neighbours[(y+v)*8+x+u]=nullptr;
                Key origin=corner(x,y)+Key{int(d.x>0),int(d.y>0),int(d.z>0)};
                Key size{d.x?0:w,d.x?w:(d.z?h:0),int(!d.z)};
                int flags=a.flags|b->flags;
                float area=(flags&Glass)?0.f:(flags&Grille)?.45f:(flags&Leaf)?.68f:1.f;
                a.exits.push_back({b->origin,origin,size,(flags&Glass)?.72f:(flags&Grille)?.45f:1.f,
                                   area*w*h,!(flags&(Glass|Grille))});
            }
        }
        return a.exits;
    }
    // Sky reachability is independent of the local air simulation extent
    // and of the display cut. Unknown cells never create an exterior edge.
    Buffer connect(Input data) {
        flush();
        center=take<Key>(data);
        Room *seed=at(center);
        inside=seed!=nullptr;
        bool sky=false;
        Set sight,air,pass,exits;
        std::vector<Room *> rooms;
        auto near=[&](Key p){return std::abs(p.x-center.x)<24&&std::abs(p.y-center.y)<24&&std::abs(p.z-center.z)<=3;};
        for (int mode=0;seed&&mode<3;++mode) {
            Set &seen=mode==0?sight:mode==1?air:pass;
            std::vector<Room *> queue{seed};
            seen.insert(seed->origin);
            for (size_t i=0;i<queue.size();++i) {
                Room &a=*queue[i];
                if (!mode) {
                    sky|=bool(a.flags&Sky);
                    if (near(a.origin)) rooms.push_back(&a);
                }
                if ((mode||sky)&&!near(a.origin)) continue;
                if (mode==1&&(a.flags&Glass)) continue;
                for (auto &e:edges(a)) {
                    if ((mode==1&&!e.area)||(mode==2&&!e.passable)) continue;
                    if (!seen.insert(e.to).second) continue;
                    auto b=at(e.to);
                    if (!mode&&near(e.to)&&((b->flags&(Leaf|Glass))||e.to.z!=a.origin.z)) exits.insert(e.to);
                    queue.push_back(b);
                }
            }
        }
        inside=seed&&!(seed->flags&Sky);
        Buffer out;
        put(out,uint32_t(int(inside)+2*sky));
        put(out,uint32_t(exits.size()));
        for (auto p:exits) put(out,p);
        for (auto a:rooms) {
            int flags=a->flags;
            if (air.contains(a->origin)&&!(flags&Glass)) flags|=256;
            if (pass.contains(a->origin)&&!(flags&(Glass|Grille))) flags|=512;
            put(out,a->origin); put(out,flags|(a->size.x<<16)|(a->size.y<<24));
        }
        return out;
    }
    Buffer view(Input data) {
        flush();
        auto lens=take<Projection>(data);
        int cut=take<int>(data);
        visible.clear();
        std::vector<std::pair<Room *,Window>> queue;
        if (cut>=0) {
            for (auto &[p,page]:pages) if (p.z==cut)
                for (auto &r:page.regions) {
                    Window w=lens.project(r.origin,r.size).overlap({});
                    if (w.valid()) queue.emplace_back(&r,w);
                }
        } else if (auto origin=at(center);origin&&inside) queue.emplace_back(origin,Window{});
        Table<std::vector<Window>> reached;
        while (!queue.empty()) {
            auto [room,w]=queue.back(); queue.pop_back();
            auto &spans=reached[room->origin];
            if (std::any_of(spans.begin(),spans.end(),[&](Window old){return old.contains(w);})) continue;
            if (spans.size()>=4) {
                for (auto old:spans) w=w.merge(old);
                spans.clear();
            }
            spans.push_back(w);
            visible.insert(room->origin.page());
            for (auto &e:edges(*room)) {
                if (cut>=0&&e.to.z>cut) continue;
                Window through=w.overlap(lens.project(e.corner,e.size));
                if (through.valid()) queue.emplace_back(at(e.to),through);
            }
        }
        Buffer out;
        for (auto p:visible) put(out,p);
        return out;
    }
    Buffer plan(Input data) {
        auto lens=take<Projection>(data);
        using Point=std::array<float,3>;
        auto eye=take<Point>(data),focus=take<Point>(data),forward=take<Point>(data);
        float focal=take<float>(data);
        int low=take<int>(data),high=take<int>(data),now=take<int>(data);
        int limit=take<int>(data),details=take<int>(data),indoor=take<int>(data);
        Set warm,through;
        while (!data.empty()) warm.insert(take<Key>(data));
        for (auto p:visible) {
            through.insert({p.x>>1,p.y>>1,p.z});
            for (auto d:steps) through.insert({(p.x+d.x)>>1,(p.y+d.y)>>1,p.z+d.z});
        }
        struct Candidate {Key k;float score;int bucket,levels;bool refine;};
        std::vector<Candidate> choices;
        auto gap=[](Point a,Point b,float extent) {
            float r=0;
            for (int i=0;i<3;++i) {
                float v=std::max(0.f,std::abs(a[i]-b[i])-(i==1?.62f:extent));
                r+=v*v;
            }
            return std::sqrt(r);
        };
        std::array<Set,height> ancestors;
        for (Key k:warm) for (auto &layer:ancestors) {k=parent(k);layer.insert(k);}
        auto visit=[&](auto &self,Key s,int layer)->void {
            int side=32<<layer;
            Point middle{float(side*s.x+side/2),s.z+.5f,float(side*s.y+side/2)};
            if (!ancestors[layer].contains(s)&&gap(middle,eye,side*.5f)>24&&gap(middle,focus,side*.5f)>24&&
                !lens.project({side*s.x-3,side*s.y-3,s.z-2},{side+6,side+6,5}).overlap({}).valid()) return;
            uint8_t mask=branches[layer].at(s);
            for (int i=0;i<4;++i) if (mask&(1<<i)) {
                Key k{2*s.x+(i&1),2*s.y+(i>>1),s.z};
                if (layer) {self(self,k,layer-1);continue;}
                Point c{16*k.x+8.f,k.z+.5f,16*k.y+8.f};
                float eye_distance=gap(eye,c,8);
                float distance=std::min(eye_distance,gap(focus,c,8));
                auto w=lens.project({k.x*16-2,k.y*16-2,k.z-1},{20,20,3}).overlap({});
                bool in=w.valid()&&(!indoor||through.contains(k));
                bool lease=warm.contains(k);
                if (!in&&!lease&&distance>15) continue;
                float depth=0;
                for (int i=0;i<3;++i) depth+=(c[i]-eye[i])*forward[i]-std::abs(forward[i])*(i==1?.62f:8.f);
                float error=.0625f*std::abs(focal)/(focal<0?1.f:std::max(.1f,depth));
                bool refine=error>1.2f || distance<3.75f;
                if (fine.contains(k)&&!refine) {
                    if (error>=.7f) cool.erase(k);
                    refine=error>=.7f||now-cool.try_emplace(k,now).first->second<350;
                } else cool.erase(k);
                // Rock relief also casts shadows behind the camera. Keep its
                // tessellation independent of the viewing direction; projected
                // depth can cross zero on a turn without the eye moving.
                const float scale=focal<0 ? -focal : focal/std::max(.1f,eye_distance);
                int levels=int(scale*.009f>1.2f)+int(scale*.004f>1.2f);
                if (auto it=refinement.find(k);it!=refinement.end()&&levels<it->second) {
                    const float last=(it->second==2?.004f:.009f)*scale;
                    if (last>=.7f) relax.erase(k);
                    if (last>=.7f||now-relax.try_emplace(k,now).first->second<350) levels=it->second;
                } else relax.erase(k);
                float benefit=(in?(w.r-w.l)*(w.t-w.b):.01f)*std::min(error,1024.f);
                // A deferred page must not displace a visible surface merely
                // because time passed. Keep incumbents across small lens changes.
                float score=(fine.contains(k)?1.2f:1.f)*(1.f+benefit)/(1.f+distance*.3f)/(64+costs.at(k));
                choices.push_back({k,score,distance<3.75?0:in?1:lease?2:3,levels,refine});
            }
        };
        for (const auto &[root,mask]:branches.back())
            if (root.z>=low&&root.z<=high) visit(visit,root,height-1);
        auto better=[](const Candidate &a,const Candidate &b) {
            if (a.bucket!=b.bucket) return a.bucket<b.bucket;
            if (a.score!=b.score) return a.score>b.score;
            return std::tie(a.k.z,a.k.y,a.k.x)<std::tie(b.k.z,b.k.y,b.k.x);
        };
        // Beyond the full template budget retain material/outline coverage.
        // A distant orthographic map needs no per-tile placement work.
        int count=std::min<int>(choices.size(),limit);
        std::partial_sort(choices.begin(),choices.begin()+count,choices.end(),better);
        fine.clear();
        Buffer out;
        for (int i=0;i<int(choices.size());++i) {
            auto &entry=choices[i];
            if ((i>=count||(focal<0&&-focal<14&&entry.bucket!=0))&&!warm.contains(entry.k)) {
                if (entry.bucket<=1) {put(out,entry.k);put(out,16);}
                continue;
            }
            bool detail=entry.refine&&int(fine.size())<details;
            if (detail) {fine.insert(entry.k);refinement[entry.k]=entry.levels;}
            put(out,entry.k);
            put(out,entry.bucket*2+int(detail)+(detail?entry.levels<<5:0));
        }
        std::erase_if(refinement,[&](auto &item){return !fine.contains(item.first);});
        std::erase_if(relax,[&](auto &item){return !fine.contains(item.first);});
        std::erase_if(cool,[&](auto &item){return !fine.contains(item.first);});
        return out;
    }
};
}
