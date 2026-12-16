#pragma once
#include "scene.hpp"
#include <functional>
#include <atomic>

namespace scene {
using Materials=std::array<std::array<uint8_t,2>,4096>;

// Preserve every corner's material weights. Projection masks are constant
// over a triangle, so IDs never pass through perspective interpolation.
using Mask=std::array<uint32_t,2>;
inline std::vector<Mask> palette_masks(const voxel::Mesh &src) {
    std::vector<Mask> masks;
    masks.reserve(src.vertices.size());
    for (auto s:src.styles) {
        Mask m{};
        for (int k=0;k<3;++k) {
            if (k && !(uint32_t(s[3])&(255u<<(8*(k-1))))) continue;
            auto style=uint32_t(s[k]);
            for (int axis=0;axis<2;++axis) {
                int layer=(style>>(5*axis))&31;
                if (layer!=15) m[axis]|=1u<<layer;
            }
        }
        masks.push_back(m);
    }
    return masks;
}

using WeatherMask=std::array<uint8_t,4>;
inline void emit_mesh(Buffer &out,const voxel::Mesh &src,std::span<const uint32_t> stream,
                      const std::vector<Mask> &masks,const std::vector<WeatherMask> &field,std::vector<uint32_t> &head) {
    std::vector<voxel::Point> positions,normals;
    std::vector<std::array<float,4>> styles;
    std::vector<std::array<float,2>> palette;
    std::vector<WeatherMask> masks_out;
    std::array<std::vector<uint32_t>,4> groups;
    struct Entry {Mask mask;uint32_t index,next;};
    std::vector<Entry> slots;
    size_t estimate=std::min(src.vertices.size(),stream.size()/3);
    positions.reserve(estimate); normals.reserve(estimate);
    styles.reserve(estimate); palette.reserve(estimate); slots.reserve(estimate);
    for (uint32_t v:stream) head[v]=UINT32_MAX;
    for (size_t i=0;i<stream.size();i+=3) {
        Mask m{};
        for (int j=0;j<3;++j) {
            auto mask=masks[stream[i+j]];
            m[0]|=mask[0]; m[1]|=mask[1];
        }
        int n=std::max(std::popcount(m[0]&0x7fffffu),std::popcount(m[1]));
        float x=0,z=0;
        bool oblique=false,carved=false;
        for (int j=0;j<3;++j) {
            uint32_t id=stream[i+j];
            auto normal=src.normals[id];
            float u=std::abs(normal[0]),v=std::abs(normal[2]);
            x+=u; z+=v;
            oblique|=std::min(u,v)>.31f*std::max(u,v) && std::abs(normal[1])<.96f;
            carved|=(masks[id][0]&(1u<<23))!=0;
        }
        // 15 is routed separately as wood. Integers remain exactly representable.
        if (x>z) m[0]|=1u<<15;
        if (oblique) m[1]|=1u<<15;
        if (n>1) m[1]|=1u<<23;
        auto &indices=groups[carved?3:oblique?2:n>1?1:0];
        for (int j=0;j<3;++j) {
            uint32_t v=stream[i+j], at=head[v];
            while (at!=UINT32_MAX && slots[at].mask!=m) at=slots[at].next;
            if (at==UINT32_MAX) {
                at=uint32_t(slots.size());
                slots.push_back({m,uint32_t(positions.size()),head[v]});
                head[v]=at;
                positions.push_back(src.vertices[v]);
                normals.push_back(src.normals[v]);
                styles.push_back(src.styles[v]);
                masks_out.push_back(field[v]);
                palette.push_back({float(m[0]),float(m[1])});
            }
            indices.push_back(slots[at].index);
        }
    }
    put(out,uint32_t(positions.size())); put(out,uint32_t(stream.size()));
    append(out,positions); append(out,normals); append(out,styles); append(out,palette); append(out,masks_out);
    for (auto &indices:groups) append(out,indices);
}

struct Occluders {
    std::vector<voxel::Point> vertices;

    // Opposite corners of an axis-aligned rectangle. The same quads are
    // consumed by Godot for both camera projections, before the depth pass.
    void plane(voxel::Point a,voxel::Point b) {
        auto c=a,d=b;
        int axis=a[0]!=b[0]?0:1;
        std::swap(c[axis],d[axis]);
        vertices.insert(vertices.end(),{a,c,b,d});
    }

    // The outer ring describes the real neighbours but owns no geometry.
    // Keep a margin at exposed lips, not along every tile or page seam.
    using Rows=std::array<uint16_t,10>;
    void merge(const Rows &filled,int east,int south,int z,bool walls) {
        Rows remaining=filled;
        for (auto &row:remaining) row&=0x1fe;
        for (int y=1;y<=8;++y) while (remaining[y]) {
            int x=std::countr_zero(remaining[y]);
            int w=std::countr_one(unsigned(remaining[y])>>x);
            unsigned span=((1u<<w)-1)<<x;
            int h=1;
            while (y+h<=8 && (remaining[y+h]&span)==span) ++h;
            unsigned sides=~0u;
            for (int j=y;j<y+h;++j) {
                remaining[j]&=~span;
                sides&=filled[j];
            }
            constexpr float inset=.16f;
            unsigned left=(1u<<(x-1))&sides,right=(1u<<(x+w))&sides;
            float x0=east+x-1+(left?0.f:inset),x1=east+x+w-1-(right?0.f:inset);
            unsigned rim=span|left|right;
            float y0=south+y-1+((filled[y-1]&rim)==rim?0.f:inset);
            float y1=south+y+h-1-((filled[y+h]&rim)==rim?0.f:inset);
            float bottom=z-voxel::slab_depth*.5f;
            if (!walls) {
                plane({x0,bottom,y0},{x1,bottom,y1});
                continue;
            }
            // Stay below the underside of a built slab on the next floor.
            float top=z+1.f-voxel::slab_depth-.06f;
            float cx=(x0+x1)*.5f,cy=(y0+y1)*.5f;
            plane({x0,bottom,cy},{x1,top,cy});
            plane({cx,bottom,y0},{cx,top,y1});
        }
    }
};

struct Job {
    std::shared_ptr<std::atomic<bool>> cancelled=std::make_shared<std::atomic<bool>>(false);
    static bool water(uint32_t c) {return (c&(7<<16))&&!(c&(1<<19));}
    Key key;
    int ticket,low,high,mask,levels;
    std::shared_ptr<const Catalog> catalog;
    std::shared_ptr<const Materials> materials;
    std::array<Snapshot,27> neighbours;
    std::vector<std::pair<int,uint32_t>> organic;
    std::vector<voxel::Cut> relief;

    struct Cell {uint32_t code; uint16_t material; Type type; bool hidden;};
    Cell read(int x,int y,int z) const {
        if (z<-1||z>1) return {};
        auto &page=neighbours[13+(x>>4)+3*(y>>4)+9*z];
        if (!page) return {};
        int i=(x&15)+16*(y&15);
        uint32_t code=page->cells[i];
        return {code,page->materials[i],catalog->type(code),!page->known(i)};
    }

    void occluders(Buffer &out,int q,bool has_surface) const {
        int east=8*(q&1),south=8*(q>>1);
        Occluders::Rows slabs{},walls{};
        for (int y=0;y<10;++y) for (int x=0;x<10;++x) {
            auto cell=read(east+x-1,south+y-1,0);
            auto type=cell.type;
            if (cell.hidden || !type.form || !(type.recipe&Solid)) continue;
            bool built=type.form==voxel::built_slab;
            if (!built && (!has_surface||!catalog->solid_floor)) continue;
            slabs[y]|=1u<<x;
            if (!(type.access&Air) && (built||catalog->solid_wall)) walls[y]|=1u<<x;
        }
        Occluders mesh;
        mesh.merge(slabs,key.x*16+east,key.y*16+south,key.z,false);
        mesh.merge(walls,key.x*16+east,key.y*16+south,key.z,true);
        put(out,uint32_t(mesh.vertices.size()));
        append(out,mesh.vertices);
    }

    uint32_t tile(int x,int y,int z) const {
        const auto [code,word,t,hidden]=read(x,y,z);
        if (hidden) return voxel::hidden_cell;
        if (!(code&0xfffff) || !t.form) return 0;
        if (t.form==voxel::built_slab) return t.form;
        uint32_t form=t.form, cap=t.cap, side=t.side, tint=t.tint;
        uint32_t id=word&4095;
        if (id && (*materials)[id][0]<23) {
            auto pair=(*materials)[id];
            if (t.recipe&Cover) side=pair[1];
            else if ((t.recipe&Mud)&&(pair[0]==0||pair[0]==9)) {cap=1; side=pair[1];}
            else if (!(t.recipe&Smooth)) {cap=pair[0]; side=pair[1];}
        } else id=0;
        if (code&(1<<21)) cap=5;
        if (form==3) {
            int best=-1;
            for (int i=0;i<4;++i) {
                auto d=steps[i];
                auto n=read(x+d.x,y+d.y,z);
                int score=2*int(!(n.type.access&Air)&&bool(n.code&65535))+
                    bool(read(x+d.x,y+d.y,z+1).code&65535);
                if (score>best) {best=score; form=3+i;}
            }
        }
        if (form==voxel::boulder||form==voxel::pebbles)
            form|=(Hash{}({16*key.x+x,16*key.y+y,key.z+z})&3)<<4;
        if (t.recipe&Process) {
            bool dug=word&wire::Excavated;
            bool wet=water(code);
            if (form==2) for (int i=0;i<4;++i) {
                auto d=steps[i]; auto n=read(x+d.x,y+d.y,z);
                wet|=water(n.code); dug|=bool(n.material&wire::Excavated);
            }
            form|=(t.recipe&Smooth?32:dug?16:0)|(wet?64:0);
        }
        uint32_t entry=form|(cap<<8)|(side<<16);
        if (id) return entry|32768|(((id>>8)&3)<<13)|(((id>>10)&3)<<21)|((id&255)<<24);
        return entry|((tint|(((code>>22)&15)<<4))<<24);
    }

    std::vector<WeatherMask> surface_masks(const voxel::Mesh &part,std::vector<Mask> &palette) const {
        voxel::Relief artwork(relief);
        std::vector<WeatherMask> result;
        result.reserve(part.vertices.size());
        auto quant=[](float f){return uint8_t(std::clamp(f,0.f,1.f)*255+.5f);};
        for (size_t i=0;i<part.vertices.size();++i) {
            auto p=part.vertices[i];
            float u=p[0]-.5f,v=p[2]-.5f;
            int x=int(std::floor(u)),z=int(std::floor(v));
            float sky=0,contact=0,moisture=0;
            for (int j=0;j<2;++j) for (int k=0;k<2;++k) {
                auto cell=read(x+j,z+k,0);
                if (cell.hidden) continue;
                float w=(j?u-x:1.f-u+x)*(k?v-z:1.f-v+z);
                sky+=w*float((cell.code>>20)&1);
                moisture+=w*water(cell.code);
                contact+=w*(cell.type.form==2);
                if (!relief.empty()&&x+j>=0&&x+j<16&&z+k>=0&&z+k<16)
                    for (int f=0;f<5;++f)
                        if (artwork.faces[x+j+16*(z+k)+256*f]) palette[i][0]|=1u<<23;
            }
            float a=key.x*16+p[0],b=key.y*16+p[2],h=key.z+p[1];
            float strata=voxel::strata(a*.41f,b*.41f,h*.78f,951);
            float channel=voxel::strata(a*1.6f,b*1.6f,h*.34f,851);
            float foot=std::max(0.f,1.f-4*std::abs(p[1]-std::round(p[1])));
            float dust=(1.f-sky)*foot*(.58f+.38f*channel)*std::clamp(3.f*contact,0.f,1.f);
            result.push_back({quant(.5f+.5f*strata),quant(moisture*(.62f+.38f*foot)),
                              quant(sky*(.7f+.29f*channel)),quant(dust)});
        }
        return result;
    }

    voxel::Stack stack{};
    int remaining=0;
    Buffer output;
    void prepare() {
        std::array<uint32_t,256> entries{};
        std::vector<uint32_t> sites;
        for (int z=-1;z<=1;++z) {
            if (key.z+z<low || key.z+z>high) continue;
            for (int y=-1;y<=16;++y) for (int x=-1;x<=16;++x) {
                auto entry=tile(x,y,z);
                std::memcpy(stack[(z+1)*324+(y+1)*18+x+1].data(),&entry,4);
                if (z || x<0 || y<0 || x>=16 || y>=16 || !(mask&(1<<((x>>3)+2*(y>>3))))) continue;
                auto cell=read(x,y,0);
                // Reuse the decoded surface for lights and rock decorations.
                // Bit 7 is free on revealed terrain and marks custom assembly.
                entries[x+16*y]=entry | ((cell.type.recipe&(Woody|Fittings)) ? 128u : 0u);
                // Ground cover uses the real roof and ramp even at a section cut.
                // Keep the centre index, four wall bits and slope in one word.
                if (!(cell.type.recipe&Scatter) || (cell.type.recipe&Woody) || cell.hidden || (cell.code&(7<<16)) ||
                    (read(x,y,1).code&65535)) continue;
                int walls=0, shore=0;
                for (int i=0;i<4;++i) {
                    auto d=steps[i];
                    auto n=read(x+d.x,y+d.y,0);
                    if ((n.code&65535) && !(n.type.access&Air)) walls|=1<<i;
                    if (!n.hidden && water(n.code)) shore|=1<<i;
                }
                int slope=cell.type.form==3 ? int(entry&15)-2 : 0;
                sites.push_back(uint32_t(x+16*y+(walls<<8)+(slope<<12)+(shore<<16))|(cell.code&(1u<<20)));
            }
        }
        for (auto [i,entry]:organic) std::memcpy(stack[i].data(),&entry,4);
        remaining=mask;
        auto &out=output;
        put(out,ticket); put(out,key); put(out,mask);
        put(out,entries);
        put(out,uint32_t(sites.size())); append(out,sites);
    }
    // A ticket owns the complete immutable neighbourhood and one output
    // record. Return to the scheduler after each 8x8 domain without ever
    // exposing a partially written transaction.
    bool advance() {
        if (output.empty()) prepare();
        int q=std::countr_zero(unsigned(remaining));
        if (q>=4) return true;
        remaining&=~(1<<q);
        constexpr size_t batch=3072*3;
        auto &out=output;
        auto part=catalog->brushes.build(stack,relief,{key.x*16,key.z,key.y*16},levels,q,catalog->height);
        if (!cancelled->load(std::memory_order_relaxed)) {
            float error=levels<0?voxel::simplify(part,levels):0.f;
            put(out,error*3.2f);
            occluders(out,q,!part.indices.empty());
            auto masks=palette_masks(part);
            auto weather=surface_masks(part,masks);
            for (auto &p:part.vertices) {p[0]-=8*(q&1);p[2]-=8*(q>>1);}
            std::vector<uint32_t> head(part.vertices.size());
            put(out,uint32_t((part.indices.size()+batch-1)/batch));
            for (size_t i=0;i<part.indices.size();i+=batch) {
                auto span=std::span(part.indices).subspan(i,std::min(batch,part.indices.size()-i));
                emit_mesh(out,part,span,masks,weather,head);
            }
        }
        return remaining==0;
    }
};

struct Workers {
    // Leave CPU time for the game, Godot and instance preparation.
    const unsigned parallelism=std::clamp(std::thread::hardware_concurrency()/2,2u,8u);
    std::mutex lock;
    std::condition_variable wake;
    std::vector<std::thread> threads;
    std::deque<Job> queue;
    std::deque<std::function<void()>> idle;
    std::deque<std::pair<int,Buffer>> finished;
    std::unordered_map<int,std::shared_ptr<std::atomic<bool>>> live;
    size_t ready_bytes=0;
    bool stopping=false;
    unsigned limit=std::min(3u,parallelism),running=0,external=0,waiting=0;
    // Both queues share the same admission counter. Never hold the lock
    // across a job, decoder callback, mesh boundary, or Godot operation.
    void permits(int op) {
        std::unique_lock guard(lock);
        if (op>0) limit=std::clamp(unsigned(op),1u,parallelism);
        else if (op==0) {
            ++waiting;
            wake.wait(guard,[&]{return running+external<limit;});
            --waiting;
            ++external;
        } else if (external) --external;
        wake.notify_all();
    }
    bool available() const {
        return !queue.empty()&&finished.size()<16&&ready_bytes<(32u<<20);
    }

    void run() {
        for (;;) {
            std::unique_lock guard(lock);
            wake.wait(guard,[&]{return stopping||(!waiting && running+external<limit && (available()||!idle.empty()));});
            if (stopping) return;
            if (!available()) {
                auto task=std::move(idle.front());idle.pop_front();
                ++running; guard.unlock();
                task();
                guard.lock(); --running; wake.notify_all(); continue;
            }
            Job job=std::move(queue.front());
            queue.pop_front();
            if (!live.contains(job.ticket)) continue;
            ++running; guard.unlock();
            bool done=true;
            try {done=job.advance();}
            catch (const std::exception &e) {
                std::fprintf(stderr,"Fortress surface: %s\n",e.what());
                auto &data=job.output; data.clear();
                put(data,job.ticket); put(data,job.key); put(data,int(0));
            }
            guard.lock(); --running; wake.notify_all();
            if (!live.contains(job.ticket)||live.at(job.ticket)!=job.cancelled) continue;
            if (done) {
                ready_bytes+=job.output.size();
                finished.emplace_back(job.ticket,std::move(job.output));
            } else {
                queue.emplace_back(std::move(job));
                wake.notify_all();
            }
        }
    }
    void start() {
        if (threads.empty()) {
            stopping=false;
            for (unsigned i=0;i<parallelism;++i) threads.emplace_back([this]{run();});
        }
    }
    void background(std::function<void()> task) {
        std::lock_guard guard(lock);
        start();
        idle.emplace_back(std::move(task));
        wake.notify_all();
    }
    void enqueue(Job job) {
        std::lock_guard guard(lock);
        start();
        live.emplace(job.ticket,job.cancelled);
        queue.push_back(std::move(job));
        wake.notify_all();
    }
    void cancel(int ticket) {
        std::lock_guard guard(lock);
        if (auto it=live.find(ticket);it!=live.end()) *it->second=true;
        live.erase(ticket);
        std::erase_if(queue,[ticket](const Job &job){return job.ticket==ticket;});
        std::erase_if(finished,[&](const auto &result) {
            if (result.first!=ticket) return false;
            ready_bytes-=result.second.size();
            return true;
        });
        wake.notify_all();
    }
    Buffer collect() {
        std::lock_guard guard(lock);
        if (finished.empty()) return {};
        auto result=std::move(finished.front());
        live.erase(result.first); finished.pop_front();
        ready_bytes-=result.second.size();wake.notify_all();
        return std::move(result.second);
    }
    void clear() {
        std::lock_guard guard(lock);
        for (auto &[id,flag]:live) *flag=true;
        queue.clear(); idle.clear(); finished.clear(); live.clear();ready_bytes=0;
    }
    void stop() {
        {
            std::lock_guard guard(lock);
            stopping=true;
            for (auto &[id,flag]:live) *flag=true;
            queue.clear();idle.clear();
        }
        wake.notify_all();
        for (auto &worker:threads) worker.join();
        threads.clear();
        clear();
    }
    ~Workers() {stop();}
};
}
