#pragma once
#include "scene.hpp"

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

inline void emit_mesh(Buffer &out,const voxel::Mesh &src,std::span<const uint32_t> stream,
                      const std::vector<Mask> &masks,std::vector<uint32_t> &head) {
    std::vector<voxel::Point> positions,normals;
    std::vector<std::array<float,4>> styles;
    std::vector<std::array<float,2>> palette;
    std::array<std::vector<uint32_t>,3> groups;
    struct Entry {Mask mask;uint32_t index,next;};
    std::vector<Entry> slots;
    for (uint32_t v:stream) head[v]=UINT32_MAX;
    for (size_t i=0;i<stream.size();i+=3) {
        Mask m{};
        for (int j=0;j<3;++j) {
            auto mask=masks[stream[i+j]];
            m[0]|=mask[0]; m[1]|=mask[1];
        }
        int n=std::max(std::popcount(m[0]),std::popcount(m[1]));
        auto &indices=groups[std::clamp(n-1,0,2)];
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
                palette.push_back({float(m[0]),float(m[1])});
            }
            indices.push_back(slots[at].index);
        }
    }
    put(out,uint32_t(positions.size())); put(out,uint32_t(stream.size()));
    append(out,positions); append(out,normals); append(out,styles); append(out,palette);
    for (auto &indices:groups) append(out,indices);
}

struct Job {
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
            auto water=[](uint32_t c) {return (c&(7<<16))&&!(c&(1<<19));};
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

    Buffer build() const {
        voxel::Stack stack{};
        for (int z=-1;z<=1;++z) {
            if (key.z+z<low || key.z+z>high) continue;
            for (int y=-1;y<=16;++y) for (int x=-1;x<=16;++x) {
                auto entry=tile(x,y,z);
                std::memcpy(stack[(z+1)*324+(y+1)*18+x+1].data(),&entry,4);
            }
        }
        for (auto [i,entry]:organic) std::memcpy(stack[i].data(),&entry,4);
        auto parts=catalog->brushes.build(stack,relief,{key.x*16,key.z,key.y*16},levels);
        Buffer out;
        put(out,ticket); put(out,key); put(out,mask);
        // Even fully split vertices fit within one publication share.
        constexpr size_t batch=3072*3;
        for (int q=0;q<4;++q) if (mask&(1<<q)) {
            const auto &part=parts[q];
            auto masks=palette_masks(part);
            std::vector<uint32_t> head(part.vertices.size());
            put(out,uint32_t((part.indices.size()+batch-1)/batch));
            for (size_t i=0;i<part.indices.size();i+=batch) {
                auto span=std::span(part.indices).subspan(i,std::min(batch,part.indices.size()-i));
                emit_mesh(out,part,span,masks,head);
            }
        }
        return out;
    }
};

struct Workers {
    std::mutex lock;
    std::condition_variable wake;
    std::vector<std::thread> threads;
    std::deque<Job> queue;
    std::deque<std::pair<int,Buffer>> finished;
    std::unordered_set<int> live;
    bool stopping=false;

    void run() {
        for (;;) {
            std::unique_lock guard(lock);
            wake.wait(guard,[&]{return stopping||!queue.empty();});
            if (stopping) return;
            Job job=std::move(queue.front());
            queue.pop_front();
            if (!live.contains(job.ticket)) continue;
            guard.unlock();
            Buffer data;
            try {data=job.build();}
            catch (const std::exception &e) {
                std::fprintf(stderr,"Fortress surface: %s\n",e.what());
                put(data,job.ticket); put(data,job.key); put(data,int(0));
            }
            guard.lock();
            if (live.contains(job.ticket)) finished.emplace_back(job.ticket,std::move(data));
        }
    }
    void enqueue(Job job) {
        std::lock_guard guard(lock);
        if (threads.empty()) {
            stopping=false;
            for (int i=0;i<4;++i) threads.emplace_back([this]{run();});
        }
        live.insert(job.ticket);
        queue.push_back(std::move(job));
        wake.notify_one();
    }
    void cancel(int ticket) {
        std::lock_guard guard(lock);
        live.erase(ticket);
        std::erase_if(queue,[ticket](const Job &job){return job.ticket==ticket;});
        std::erase_if(finished,[ticket](const auto &result){return result.first==ticket;});
    }
    Buffer collect() {
        std::lock_guard guard(lock);
        if (finished.empty()) return {};
        auto result=std::move(finished.front());
        live.erase(result.first); finished.pop_front();
        return std::move(result.second);
    }
    void clear() {
        std::lock_guard guard(lock);
        queue.clear(); finished.clear(); live.clear();
    }
    void stop() {
        {
            std::lock_guard guard(lock);
            stopping=true;
        }
        wake.notify_all();
        for (auto &worker:threads) worker.join();
        threads.clear();
        clear();
    }
    ~Workers() {stop();}
};
}
