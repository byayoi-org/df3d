#pragma once
#include "stream.hpp"
#include "scene_surface.hpp"
#include <condition_variable>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <span>
#include <thread>
#include <unordered_map>
#include <unordered_set>

namespace scene {
using Buffer = std::vector<uint8_t>;
using Input = std::span<const uint8_t>;
using voxel::require;

template<class T> T take(Input &data) {
    static_assert(std::is_trivially_copyable_v<T>);
    require(data.size()>=sizeof(T),"short scene record");
    T value;
    std::memcpy(&value,data.data(),sizeof value);
    data=data.subspan(sizeof value);
    return value;
}
template<class T> void put(Buffer &out,const T &value) {
    static_assert(std::is_trivially_copyable_v<T>);
    auto p=reinterpret_cast<const uint8_t *>(&value);
    out.insert(out.end(),p,p+sizeof value);
}
template<class T> void append(Buffer &out,const std::vector<T> &values) {
    if (values.empty()) return;
    auto p=reinterpret_cast<const uint8_t *>(values.data());
    out.insert(out.end(),p,p+values.size()*sizeof(T));
}

struct Key {
    int x,y,z;
    bool operator==(const Key &) const = default;
    Key operator+(Key b) const {return {x+b.x,y+b.y,z+b.z};}
    Key block() const {return {x>>4,y>>4,z};}
    Key page() const {return {x>>3,y>>3,z};}
    int cell() const {return (x&15)+16*(y&15);}
    int local() const {return (x&7)+8*(y&7);}
};
struct Hash {
    size_t operator()(Key p) const {
        return uint32_t(p.x)*73856093u ^ uint32_t(p.y)*19349663u ^ uint32_t(p.z)*83492791u;
    }
};
template<class T> using Table=std::unordered_map<Key,T,Hash>;
constexpr Key steps[]={{0,1,0},{1,0,0},{0,-1,0},{-1,0,0},{0,0,1},{0,0,-1}};

enum Access : uint8_t { Air=1, Shaft=2, Leaf=4, Shut=8, Sky=16, Glass=32, Grille=64, Hatch=128 };
enum Recipe : uint8_t { Smooth=1, Cover=2, Mud=4, Woody=8, Scatter=16, Process=32 };
struct Type {
    uint8_t form, cap, side, tint, recipe, access, outline;
};
struct Footprint {
    uint16_t material;
    uint8_t cap,side,shape,hue,liquid,x,y,w,h;
};
struct Page {
    std::array<uint32_t,256> cells{};
    std::array<uint16_t,256> materials{};
    std::array<uint16_t,16> hidden{};
    std::array<int32_t,256> plants{};
    std::array<uint16_t,4> cost{};
    uint32_t flags=0;
    std::array<uint16_t,5> ranges{};
    std::vector<Footprint> outlines;
    bool known(int i) const {return !(hidden[i/16] & (1u<<(i%16)));}
};
using Snapshot=std::shared_ptr<const Page>;
struct Change {
    Key key;
    Snapshot data;
    uint32_t dirty;
};
struct Commit {
    uint64_t epoch, sequence;
    std::vector<Change> edits;
};
struct Catalog {
    voxel::Brushes brushes;
    std::vector<Type> types;
    Type type(uint32_t cell) const {
        uint16_t id=cell;
        return id<types.size()?types[id]:Type{};
    }
};

// Each child owns disjoint runs. The decoder reduces equal floor and wall
// cells before publication. No geometry is inferred inside hidden intervals.
inline void summarize(const Catalog &catalog,Page &page) {
    page.outlines.clear();
    for (int q=0;q<4;++q) {
        page.ranges[q]=uint16_t(page.outlines.size());
        std::array<uint64_t,64> mask{};
        for (int i=0;i<64;++i) {
            int j=(q&1)*8+(q>>1)*128+(i&7)+(i>>3)*16;
            const auto code=page.cells[j];
            if (!page.known(j)||!(code&0xfffff)) continue;
            auto t=catalog.type(code);
            auto liquid=(code>>16)&15;
            if (!t.outline && !liquid) continue;
            mask[i]=(uint64_t(page.materials[j]&4095)<<32)|(liquid<<24)|(t.tint<<20)|
                (t.outline<<16)|(t.side<<8)|t.cap;
        }
        for (int i=0;i<64;++i) {
            auto value=mask[i];
            if (!value) continue;
            int x=i%8,y=i/8,w=1,h=1;
            int shape=int(value>>16)&15;
            if (shape<3) {
                while (x+w<8&&mask[i+w]==value) ++w;
                while (y+h<8) {
                    int j=0;
                    while (j<w&&mask[i+8*h+j]==value) ++j;
                    if (j<w) break;
                    ++h;
                }
            }
            for (int v=0;v<h;++v) for (int u=0;u<w;++u) mask[i+v*8+u]=0;
            page.outlines.push_back({uint16_t(value>>32),uint8_t(value),uint8_t(value>>8),
                uint8_t(shape),uint8_t((value>>20)&15),uint8_t(value>>24),
                uint8_t(x+8*(q&1)),uint8_t(y+8*(q>>1)),uint8_t(w),uint8_t(h)});
        }
    }
    page.ranges[4]=uint16_t(page.outlines.size());
}

// One producer owns partial records and the latest decoded facts. Only a
// validated End transfers references to the consumer. The producer can be
// several complete batches ahead without changing the scene being drawn.
struct Decoder {
    Buffer pending;
    size_t offset=0;
    uint64_t epoch=0,sequence=0;
    Table<Snapshot> pages;
    std::vector<wire::Header> headers;
    std::vector<Buffer> records;
    std::mutex lock;
    std::deque<Commit> commits;

    void reset() {
        pending.clear(); offset=0;
        headers.clear(); records.clear(); pages.clear();
        std::lock_guard guard(lock);
        commits.clear(); epoch=sequence=0;
    }

    Buffer decode(const Catalog &catalog,Input data,wire::Mode mode,Commit &batch) {
        auto h=take<wire::Page>(data);
        Key key{h.x,h.y,h.z};
        auto page=std::make_shared<Page>();
        const auto previous=pages.find(key);
        bool fresh=previous==pages.end();
        if (!fresh && mode==wire::Patch) *page=*previous->second;
        uint8_t left=15,top=15,right=0,bottom=0;
        uint8_t changed=mode==wire::Patch&&!fresh?0:3;
        uint32_t dirty=fresh||mode!=wire::Patch?15:0;
        if (mode==wire::Erase) {
            changed|=4;
            left=top=0; right=bottom=15;
            dirty=15;
        }
        for (int y=0;y<16;++y) {
            uint16_t old=fresh?0:previous->second->hidden[y];
            if (old!=h.hidden[y]) changed|=2;
            if (h.hidden[y]&~old) changed|=4;
            for (int x=0;x<16;++x) {
                int i=x+16*y;
                bool supplied=h.dirty[y]&(1u<<x);
                if (!supplied&&!((h.hidden[y]^old)&(1u<<x))) continue;
                left=std::min<int>(left,x); right=std::max<int>(right,x);
                top=std::min<int>(top,y); bottom=std::max<int>(bottom,y);
                for (int q=0;q<4;++q)
                    if (std::abs(2*x-7-16*(q&1))<=9 && std::abs(2*y-7-16*(q>>1))<=9) dirty|=1u<<q;
                bool hidden=h.hidden[y]&(1u<<x);
                require(hidden||supplied||mode==wire::Erase,"revealed cell without facts");
                uint32_t raw=hidden||!supplied?0:take<uint32_t>(data);
                if ((raw^page->cells[i])&0x10ffff) changed|=1;
                page->cells[i]=raw;
                page->materials[i]=hidden||!supplied?0:take<uint16_t>(data);
                page->plants[i]=(raw>>22)>=16?take<int32_t>(data):0;
            }
        }
        require(data.empty(),"unexpected tile bytes");
        page->hidden=h.hidden;
        page->cost={}; page->flags=0;
        Buffer special;
        for (int i=0;i<256;++i) {
            uint32_t cell=page->cells[i];
            if (cell) page->flags|=1;
            if (!(cell&0xfffff)) continue;
            page->flags|=2;
            auto type=catalog.type(cell);
            page->cost[((i>>3)&1)+((i>>6)&2)]+=1+3*bool(type.recipe&Woody)+2*(type.form==15);
            if (type.recipe&(Woody|Scatter)) special.push_back(i);
        }
        if (page->flags&2) summarize(catalog,*page);
        if (mode==wire::Erase) pages.erase(key);
        else pages[key]=page;
        batch.edits.push_back({key,mode==wire::Erase?Snapshot{}:page,dirty});
        Buffer out;
        put(out,h.x); put(out,h.y); put(out,h.z);
        put(out,left); put(out,top); put(out,right); put(out,bottom);
        put(out,changed); put(out,uint8_t(page->flags)); put(out,uint8_t(dirty));
        put(out,page->hidden);
        if (page->flags) put(out,page->cells);
        if (page->flags&2) put(out,page->materials);
        append(out,special);
        return out;
    }

    void finish(const Catalog &catalog,wire::Header end,Input data,Buffer &out) {
        auto marker=take<wire::End>(data);
        require(data.empty()&&marker.records==headers.size(),"incomplete DF batch");
        if (end.epoch!=epoch) {
            pages.clear(); epoch=end.epoch; sequence=0;
        }
        require(end.sequence>sequence,"out of order DF batch");
        sequence=end.sequence;
        Commit batch{epoch,sequence,{}};
        put(out,epoch); put(out,sequence); put(out,marker.lastTick); put(out,marker.requestGeneration);
        put(out,marker.records);
        for (size_t i=0;i<headers.size();++i) {
            auto h=headers[i];
            if (h.kind=='D'&&h.mode!=wire::Unavailable)
                records[i]=decode(catalog,records[i],h.mode,batch);
            put(out,h.kind); put(out,h.mode); put(out,uint32_t(records[i].size()));
            append(out,records[i]);
        }
        records.clear(); headers.clear();
        std::lock_guard guard(lock);
        commits.push_back(std::move(batch));
    }

    Buffer feed(const Catalog &catalog,Input data) {
        pending.insert(pending.end(),data.begin(),data.end());
        Buffer out;
        while (pending.size()-offset>=sizeof(wire::Header)) {
            auto cursor=Input(pending).subspan(offset);
            auto h=take<wire::Header>(cursor);
            require(h.magic==wire::Magic&&h.bytes<=128*1024*1024,"invalid DF header");
            if (cursor.size()<h.bytes) break;
            if (!headers.empty()) require(headers[0].epoch==h.epoch&&headers[0].sequence==h.sequence,"mixed DF batches");
            if (h.kind=='!') finish(catalog,h,cursor.first(h.bytes),out);
            else {
                headers.push_back(h);
                records.emplace_back(cursor.begin(),cursor.begin()+h.bytes);
            }
            offset+=sizeof h+h.bytes;
        }
        if (offset && offset>=pending.size()/2) {
            pending.erase(pending.begin(),pending.begin()+offset);
            offset=0;
        }
        return out;
    }
    Commit consume(Input data) {
        uint64_t session=take<uint64_t>(data), id=take<uint64_t>(data);
        std::lock_guard guard(lock);
        require(!commits.empty()&&commits.front().epoch==session&&commits.front().sequence==id,"stale scene batch");
        Commit change=std::move(commits.front());
        commits.pop_front();
        return change;
    }
};
}
