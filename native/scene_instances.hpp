#pragma once
#include "scene.hpp"

namespace scene {
// A range is one engine MultiMesh. Preserve the slot of a surviving host
// wherever possible, filling holes from the tail before dropping a range.
struct Instances {
    using Row=std::array<float,16>;
    struct Pool {
        uint64_t mesh{};
        std::vector<uint64_t> slots;
        std::vector<Row> rows;

        void assign(Input &data,Buffer &out,int index,int stride) {
            auto resource=take<uint64_t>(data);
            auto count=take<int>(data);
            require(count>0 && size_t(count)<=data.size()/(sizeof(Row)+4),"invalid instance count");
            if (mesh!=resource) {
                mesh=resource;
                slots.clear();
                rows.clear();
            }
            std::unordered_map<uint64_t,int> incoming;
            std::vector<uint64_t> tags(count);
            std::unordered_map<uint32_t,uint32_t> ordinals;
            for (int i=0;i<count;++i) {
                auto host=take<uint32_t>(data);
                tags[i]=uint64_t(host)<<32 | ordinals[host]++;
                if (!slots.empty()) incoming.emplace(tags[i],i);
            }
            std::vector<int> order(count,-1);
            std::vector<bool> used(count);
            slots.resize(std::min(size_t(count),slots.size()));
            for (size_t i=0;i<slots.size();++i) {
                auto found=incoming.find(slots[i]);
                if (found==incoming.end()) continue;
                order[i]=found->second;
                used[found->second]=true;
            }
            slots.resize(count);
            auto prior=rows.size();
            rows.resize(count);
            int cursor=0;
            for (int first=0;first<count;first+=stride) {
                int end=std::min(first+stride,count);
                bool dirty=prior<size_t(end) || (end==count && prior>size_t(count) && count%stride);
                for (int i=first;i<end;++i) {
                    int src=order[i];
                    if (src<0) {
                        while (used[cursor]) ++cursor;
                        src=cursor++;
                    }
                    auto bytes=data.data()+sizeof(Row)*src;
                    if (slots[i]!=tags[src] || std::memcmp(rows[i].data(),bytes,sizeof(Row))) {
                        slots[i]=tags[src];
                        std::memcpy(rows[i].data(),bytes,sizeof(Row));
                        dirty=true;
                    }
                }
                if (!dirty) continue;
                put(out,index); put(out,first/stride); put(out,end-first);
                auto bytes=reinterpret_cast<const uint8_t *>(rows[first].data());
                out.insert(out.end(),bytes,bytes+sizeof(Row)*(end-first));
            }
            data=data.subspan(sizeof(Row)*count);
        }
    };
    using Group=std::unordered_map<std::string,Pool>;
    std::unordered_map<uint64_t,Group> groups;

    Buffer publish(Input data) {
        auto owner=take<uint64_t>(data);
        if (data.empty()) {groups.erase(owner);return {};}
        int stride=take<int>(data);
        require(stride>0 && stride<=1024,"invalid instance range");
        auto &live=groups[owner];
        Group next;
        Buffer result;
        for (int index=0;!data.empty();++index) {
            auto size=take<uint32_t>(data);
            require(size && size<=data.size(),"invalid instance template");
            std::string key(reinterpret_cast<const char *>(data.data()),size);
            data=data.subspan(size);
            auto &pool=next[key];
            if (auto it=live.find(key);it!=live.end()) pool=std::move(it->second);
            pool.assign(data,result,index,stride);
        }
        live.swap(next);
        return result;
    }
};
}
