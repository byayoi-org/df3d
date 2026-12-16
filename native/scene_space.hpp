#pragma once
#include "residency.hpp"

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
        struct Clip {double x,y,w;};
        std::array<Clip,8> corners;
        constexpr double near_w=.001;
        auto include=[&](Clip a) {
            float u=float(a.x/a.w),v=float(a.y/a.w);
            out=out.merge({u-.004f,v-.004f,u+.004f,v+.004f});
        };
        unsigned front=0;
        for (int i=0;i<8;++i) {
            double x=p.x+((i&1)?size.x:0), y=p.z+((i&2)?size.z:0), z=p.y+((i&4)?size.y:0);
            auto row=[&](int n){return x*m[n]+y*m[4+n]+z*m[8+n]+m[12+n];};
            corners[i]={row(0),row(1),row(3)};
            if (corners[i].w<near_w) continue;
            front|=1u<<i;
            include(corners[i]);
        }
        // Clip crossing edges before dividing by w. A column can straddle
        // the eye plane on every storey without covering the viewport.
        if (front && front!=255) {
            for (int i=0;i<8;++i) if (front&(1u<<i)) {
                auto a=corners[i];
                for (int bit:{1,2,4}) {
                    auto b=corners[i^bit];
                    if (b.w>=near_w) continue;
                    double t=(near_w-a.w)/(b.w-a.w);
                    include({a.x+t*(b.x-a.x),a.y+t*(b.y-a.y),near_w});
                }
            }
        }
        return out;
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
    void build(Key key,const Table<uint32_t> &objects) {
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
            while (!(flags&(Grille|Glass)) && x+w<8 && equal(i+w)) ++w;
            while (!(flags&(Grille|Glass)) && y+h<8) {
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
    float stone_opening=0;
    Table<RegionPage> pages;
    Table<uint32_t> objects;
    Table<PageStats> stats;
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
    Residency residency;
    Table<int> refinement,relax;
    int rotation=0;
    std::array<float,3> last_focus{};
    int last_plan=-1;
    Set visible;
    Key center{};
    bool inside=false;

    void apply(const Change &change,const Catalog &catalog) {
        auto k=change.key;
        auto &ptr=change.data;
        if (!ptr||!(ptr->flags&2)) {
            if (stats.erase(k)) place(k,false);
        } else {
            if (stats.insert_or_assign(k,ptr->stats).second) place(k,true);
        }
        for (int q=0;q<4;++q) {
            Key p{2*k.x+(q&1),2*k.y+(q>>1),k.z};
            if (!ptr) {pages.erase(p); relabel.insert(p); continue;}
            if (!(change.effects[q]&(Reveal|Occupancy))&&pages.contains(p)) continue;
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
                float fraction=1;
                bool walk=true;
                for (Room *room:{&a,b}) if (room->flags&(Glass|Grille)) {
                    auto it=objects.find(room->origin);
                    uint32_t f=it==objects.end()?0:it->second;
                    bool horizontal=(f&Grille)&&((f>>8)&255)>=3;
                    if (horizontal&&(!d.z||room->origin.z!=origin.z)) continue;
                    fraction=std::min(fraction,f?float((f>>17)&255)/255.f:stone_opening);
                    walk=false;
                }
                float area=(flags&Glass)?0.f:(flags&Leaf)?.68f:fraction;
                a.exits.push_back({b->origin,origin,size,(flags&Glass)?.82f*fraction:fraction,area*w*h,walk});
            }
        }
        return a.exits;
    }
    // Sky reachability is independent of the local air simulation extent
    // and of the display cut. Unknown cells never create an exterior edge.
    Buffer connect(Input data) {
        flush();
        center=take<Key>(data);
        stone_opening=take<float>(data);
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
        visible.clear();
        std::vector<std::pair<Room *,Window>> queue;
        if (auto origin=at(center);origin&&inside) queue.emplace_back(origin,Window{});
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
        // Match SectionView's fixed parameters before consuming any page keys.
        const auto [low,high,now,resident_limit,detail_limit,indoor,tour_radius,pressure,order_only,landing_count]
            =take<std::array<int32_t,10>>(data);
        int64_t budget=resident_limit,details=detail_limit;
        if (data.size()%sizeof(Key) || landing_count<0 || size_t(landing_count)>data.size()/sizeof(Key))
            return {255};
        Set landing;
        for (int i=0;i<landing_count;++i) landing.insert(take<Key>(data));
        Set warm,through;
        while (!data.empty()) warm.insert(take<Key>(data));
        if (indoor) for (auto p:visible) {
            through.insert({p.x>>1,p.y>>1,p.z});
            for (auto d:steps) through.insert({(p.x+d.x)>>1,(p.y+d.y)>>1,p.z+d.z});
        }
        auto stage_for=[](int band,bool lease,bool in,bool first) {
            return band==0?0:lease?1:first&&in?2:in||band==1?3:4;
        };
        auto depth_for=[&](Key k) {
            return (k.x*16+8-eye[0])*forward[0]+(k.z+.5f-eye[1])*forward[1]+(k.y*16+8-eye[2])*forward[2];
        };
        if (order_only) {
            Buffer delta;
            // A turn cannot change retention or resident LOD. Only jobs
            // still waiting on CPU, upload or publication can move.
            for (auto &[k,s]:residency.slots) {
                if (s.request<0 || (!s.needs()&&!s.stage)) continue;
                auto rank=s.rank;
                bool in=(!indoor||through.contains(k)) &&
                    lens.project({16*k.x-2,16*k.y-2,k.z-1},{20,20,3}).overlap({}).valid();
                int band=std::get<1>(rank);
                if (!band||landing.contains(k)) continue;
                bool lease=warm.contains(k);
                std::get<0>(rank)=stage_for(band,lease,in,std::get<2>(rank)==0);
                std::get<3>(rank)=!in*2+(std::get<3>(rank)&1);
                if (focal>=0) std::get<4>(rank)=std::abs(depth_for(k));
                residency.demand(k,rank,(s.request&~3)|(in?1:lease?2:3),now,delta);
            }
            return delta;
        }
        struct Candidate {
            Key k;
            float distance,depth,retain;
            int band,levels;
            bool in,lease,ground,exterior,first=false;
        };
        std::vector<Candidate> choices;
        auto gap=[](Point a,Point b,float extent) {
            float r=0;
            for (int i=0;i<3;++i) {
                float v=std::max(0.f,std::abs(a[i]-b[i])-(i==1?.62f:extent));
                r+=v*v;
            }
            return std::sqrt(r);
        };
        // Residency and rock detail must be invariant under rotation. Traverse
        // both sides of the eye, pruning projection work only on missed branches.
        const float pixels=focal<0 ? -focal : focal/std::max(.1f,gap(eye,focus,0));
        const bool overview=!indoor && pixels<14.f;
        Table<std::pair<int,size_t>> columns;
        const bool outside_tour=tour_radius>0&&!indoor;
        struct Skyline {
            std::array<uint64_t,4> covered{};
            int support=-1;
        };
        Table<Skyline> skyline;
        auto visit=[&](auto &self,Key s,int layer,bool projected)->void {
            int side=32<<layer;
            projected=projected && lens.project({side*s.x-3,side*s.y-3,s.z-2},{side+6,side+6,5}).overlap({}).valid();
            uint8_t mask=branches[layer].at(s);
            for (int i=0;i<4;++i) if (mask&(1<<i)) {
                Key k{2*s.x+(i&1),2*s.y+(i>>1),s.z};
                if (layer) {self(self,k,layer-1,projected);continue;}
                Point c{16*k.x+8.f,k.z+.5f,16*k.y+8.f};
                float eye_distance=gap(eye,c,8);
                float distance=std::min(eye_distance,gap(focus,c,8));
                bool in=projected && (!indoor||through.contains(k)) &&
                        lens.project({k.x*16-2,k.y*16-2,k.z-1},{20,20,3}).overlap({}).valid();
                // Measure to the box, so crossing a block edge never drops the
                // ground underfoot. Beyond 64 tiles use 64-tile shells.
                int band=distance<8 ? 0 : distance<32 ? 1 : distance<64 ? 2 : 3+int((distance-64)/64);
                const float scale=focal<0 ? -focal : focal/std::max(.1f,eye_distance);
                int levels=int(scale*.016f>1.2f)+int(scale*.007f>1.2f);
                // Negative levels are constrained simplifications of this
                // storey. The error is in tiles, just like the eye distance.
                if (!levels && (focal<0 || distance>=32) && scale*.034f<=1.2f) levels=-1;
                if (levels==-1 && (focal<0 || distance>=64) && scale*.078f<=1.2f) levels=-2;
                if (landing.contains(k)) {levels=2;band=0;distance=0;}
                if (warm.contains(k)) levels=std::max(0,levels);
                if (auto it=refinement.find(k);it!=refinement.end()&&levels<it->second) {
                    constexpr float errors[]={.078f,.034f,.016f,.007f};
                    const float last=errors[it->second+1]*scale;
                    if (last>=.7f) relax.erase(k);
                    if (last>=.7f||now-relax.try_emplace(k,now).first->second<350) levels=it->second;
                } else relax.erase(k);
                const auto &page=stats.at(k);
                if (overview && page.ground) {
                    int cover=page.ground+2*page.outside;
                    auto &best=columns[{k.x,k.y,0}];
                    if (cover>best.first || (cover==best.first && k.z>choices[best.second].k.z))
                        best={cover,choices.size()};
                }
                float retain=distance-(refinement.contains(k)?4.f:0.f);
                choices.push_back({k,distance,std::abs(depth_for(k)),retain,band,levels,in,warm.contains(k),page.ground!=0,page.outside!=0});
                // A tower may cover only a few tiles of a 16x16 column. Reserve
                // every storey contributing to its skyline or the ground around it.
                // This is a scheduling hint only: overhangs never cull lower rooms.
                if (outside_tour && std::abs(c[0]-eye[0])<=tour_radius+8 && std::abs(c[2]-eye[2])<=tour_radius+8) {
                    auto &column=skyline[{k.x,k.y,0}];
                    auto &first=choices.back().first;
                    // Publication waits for the occupied floor immediately below a roof.
                    // Carry priority down the same chain, stopping at air or eye level.
                    first=column.support==k.z;
                    for (int j=0;j<4;++j) {
                        if (page.exposed[j]&~column.covered[j]) first=true;
                        column.covered[j]|=page.exposed[j];
                    }
                    if (first && k.z>focus[1]) column.support=k.z-1;
                }
            }
        };
        std::vector<Key> roots;
        for (const auto &[root,mask]:branches.back())
            if (root.z>=low&&root.z<=high) roots.push_back(root);
        if (outside_tour) std::sort(roots.begin(),roots.end(),[](Key a,Key b){return a.z>b.z;});
        for (Key root:roots) visit(visit,root,height-1,true);
        for (Key k:landing) if ((k.z<low||k.z>high)&&stats.contains(k))
            choices.push_back({k,0,0,0,0,2,true,true,true,false});
        for (const auto &column:columns) choices[column.second.second].first=true;

        // Select once by position. Keep a four-tile overlap at a full budget,
        // and allocate the refinement allowance before applying view priority.
        auto resident=[&](const Candidate &a) {
            // Retain exterior relief ahead of buried floors in open air.
            bool horizon=!indoor && a.exterior;
            return std::tuple{!landing.contains(a.k),a.band!=0,!a.lease,!a.first,a.band>1,!horizon,!a.ground,a.retain,a.k.z,a.k.y,a.k.x};
        };
        auto worse=[&](const Candidate &a,const Candidate &b){return resident(a)>resident(b);};
        std::make_heap(choices.begin(),choices.end(),worse);
        Table<int> next;
        std::vector<Candidate> selected;
        while (!choices.empty()) {
            std::pop_heap(choices.begin(),choices.end(),worse);
            auto a=choices.back(); choices.pop_back();
            auto it=residency.slots.find(a.k);
            auto &info=stats.at(a.k);
            int64_t estimate=8192+info.ground*(a.levels==-2?480:a.levels==-1?1024:3300);
            if (it!=residency.slots.end()) {
                auto &s=it->second;
                estimate=std::max<int64_t>(s.bytes?s.bytes:estimate,s.pending);
            }
            if (a.band && !a.lease && estimate>budget) continue;
            if (a.levels>0 && !landing.contains(a.k)) {
                if (details<estimate && a.band) a.levels=0;
                else details-=estimate;
            }
            budget-=estimate;
            next.emplace(a.k,a.levels);
            selected.push_back(a);
        }
        // Propagate a fine neighbour across the LOD boundary before
        // publishing any demand. Absent neighbours keep their pinned rim.
        for (int pass=0;pass<4;++pass) for (auto &[k,level]:next)
            for (auto d:steps) if (auto n=next.find(k+d);n!=next.end())
                level=std::max(level,n->second-1);
        refinement.swap(next);
        std::erase_if(relax,[&](auto &item){return !refinement.contains(item.first);});
        Buffer delta;
        for (auto it=residency.slots.begin();it!=residency.slots.end();) {
            Key k=(it++)->first;
            if (!refinement.contains(k)) residency.retire(k,now,pressure||!stats.contains(k),delta);
        }
        float speed=0;
        if (last_plan>0&&now>last_plan) speed=std::min(4.f,gap(last_focus,focus,0)*1000.f/float(now-last_plan));
        last_plan=now;
        last_focus=focus;
        int rotate=rotation++%64;
        for (auto &a:selected) {
            int stage=landing.contains(a.k)?-1:stage_for(a.band,a.lease,a.in,a.first);
            int bucket=a.band==0?0:a.in?1:a.lease?2:3;
            int radius=pressure?16:32;
            auto it=residency.slots.find(a.k);
            if (it!=residency.slots.end()&&it->second.request>=0&&(it->second.request&32)) radius+=8;
            int flags=bucket|((refinement.at(a.k)+2)<<2)|(int(a.distance<radius)<<5)|
                      (int(a.distance<4)<<6)|(int(landing.contains(a.k))<<7);
            auto &slot=residency.slots[a.k];
            const auto &page=stats.at(a.k);
            int level=refinement.at(a.k);
            int old=slot.bytes?slot.published:-3;
            if (slot.waiting_since<0&&(old!=level||slot.dirty)) slot.waiting_since=now;
            float age=slot.waiting_since<0?0.f:float(now-slot.waiting_since);
            auto window=lens.project({16*a.k.x,16*a.k.y,a.k.z},{16,16,1}).overlap({});
            slot.area=window.valid()?(window.r-window.l)*(window.t-window.b)*.25f:0.f;
            int sector=std::clamp(int((window.l+window.r+2)*2),0,7)+8*std::clamp(int((window.b+window.t+2)*2),0,7);
            float scale=focal<0?-focal:focal/std::max(.125f,a.distance);
            constexpr float deviations[]={1.f,.078f,.034f,.016f,.007f,0.f};
            slot.projected_error=scale*std::max(.001f,deviations[std::clamp(old+3,0,5)]-deviations[level+3]);
            slot.transfer=slot.pending?slot.pending:8192+page.ground*(level<0?(level==-2?480:1024):3300*(level+1));
            slot.growth=slot.transfer>slot.bytes?slot.transfer-slot.bytes:0;
            slot.cpu_ms=.08f+float(slot.transfer)*.000004f;
            float cost=slot.cpu_ms+slot.transfer*(pressure?8.f:4.f)/1048576.f+slot.growth/1048576.f;
            slot.arrive=(a.in||!a.band||landing.contains(a.k))?0.f:1000*a.distance/std::max(.25f,speed);
            float latest=slot.arrive-cost-age;
            bool hard=stage<=0||a.lease||(slot.dirty&&slot.bytes);
            if (!hard&&age>1200.f) stage=std::max(1,stage-int(age/1200.f));
            float merit=(slot.area+.0001f)*slot.projected_error/cost;
            int round=overview&&a.in&&!hard?(sector+64-rotate)%64:a.band;
            if (overview&&a.in&&!hard) stage=a.first?2:3;
            Residency::Rank rank{stage,round,a.first?0:a.ground?1:2,!a.in*2+!a.exterior,
                std::floor(latest/16.f)-std::log2(1.f+merit)-age*.002f,a.k.z,a.k.y,a.k.x};
            residency.demand(a.k,rank,flags,now,delta);
        }
        return delta;
    }
};
}
