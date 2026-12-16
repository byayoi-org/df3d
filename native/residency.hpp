#pragma once
#include "scene.hpp"

namespace scene {
// The same rank drives collection, upload and selection of a victim. Keys are
// part of the order so re-insertion cannot change the outcome of a tie.
struct Residency {
    // A rejected page keeps its resident mesh. Do not regenerate the same
    // packet on every frame while both the input and requested LOD are unchanged.
    static constexpr int rejected=-2;
    using Rank=std::tuple<int,int,int,int,float,int,int,int>;
    using Queue=std::set<Rank>;
    struct Slot {
        Rank rank{};
        int request=-1, published=-1, stage=0;
        int expiry=0,waiting_since=-1;
        float arrive=0,area=0,projected_error=0,cpu_ms=0;
        uint32_t transfer=0,growth=0;
        uint32_t bytes=0, pending=0;
        bool dirty=true;
        int level() const {return ((request>>2)&7)-2;}
        bool needs() const {return request>=0&&(dirty||published!=level());}
    };
    Table<Slot> slots;
    Queue queued,ready;
    int64_t resident=0,staged=0;
    static Key key(const Rank &r) {return {std::get<7>(r),std::get<6>(r),std::get<5>(r)};}
    static void change(Buffer &delta,Key k,int32_t flags) {
        put(delta,std::array<int32_t,4>{k.x,k.y,k.z,flags});
    }
    void detach(Slot &s) {
        if (!s.stage) queued.erase(s.rank);
        if (s.stage==2) ready.erase(s.rank);
    }
    void attach(Slot &s) {
        if (s.request<0) return;
        if (!s.stage && s.needs()) queued.insert(s.rank);
        if (s.stage==2) ready.insert(s.rank);
    }
    void demand(Key k,Rank rank,int flags,int now,Buffer &delta) {
        auto &s=slots[k];
        s.expiry=now+1500;
        if (s.rank==rank&&s.request==flags) return;
        detach(s);
        if (s.request!=flags) change(delta,k,flags);
        int old_level=s.level();
        s.rank=rank;
        s.request=flags;
        if (s.stage==rejected && s.level()!=old_level) s.stage=0;
        attach(s);
    }
    void retire(Key k,int now,bool urgent,Buffer &delta) {
        auto &s=slots.at(k);
        if (s.request>=0) {
            detach(s);
            s.request=-1;
            change(delta,k,-1);
        }
        if (urgent||now>=s.expiry||!s.bytes) {
            change(delta,k,-2);
            resident-=s.bytes;
            staged-=s.pending;
            slots.erase(k);
        }
    }
    Buffer work(Input data) {
        // One batched state transition per changed page. Reservations are
        // exchanged for published bytes only at the four-quadrant handoff.
        auto count=take<int>(data);
        while (!data.empty()) {
            Key k=take<Key>(data);
            int state=take<int>(data);
            auto value=take<uint32_t>(data);
            auto it=slots.find(k);
            if (it==slots.end()) continue;
            auto &s=it->second;
            detach(s);
            if (state==-1) {
                s.dirty=true; s.waiting_since=-1;
                if (s.stage==rejected) s.stage=0;
            } else {
                staged-=s.pending;
                s.pending=state==2||state==1?value:0;
                staged+=s.pending;
                s.stage=state<=2?state:0;
                if (state>=3) {
                    resident+=int64_t(value)-s.bytes;
                    s.bytes=value;
                    s.published=state-5;
                    s.dirty=false; s.waiting_since=-1;
                }
            }
            attach(s);
        }
        Buffer out;
        put(out,int(queued.size()));
        put(out,int(ready.size()));
        put(out,resident);put(out,staged);
        for (auto &rank:ready) put(out,key(rank));
        for (auto &rank:queued) {
            if (count--<=0) break;
            put(out,key(rank));
        }
        return out;
    }
};
}
