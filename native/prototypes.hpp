#pragma once
#include "scene.hpp"

namespace scene {
// The directory contains authoring coordinates and byte addresses, never
// engine object IDs. Residency and consumers are independent of the catalog.
struct Prototypes {
    using Vec=std::array<float,3>;
    using Transform=std::array<float,12>;
    struct Level { uint64_t offset; float error; uint32_t bytes,indices; };
    struct Model {
        Vec lo,hi;
        int material,flags,optical,ray;
        std::vector<Level> levels;
        std::vector<std::array<float,10>> joints;
        uint32_t resident=0;
        int base=0;
    };
    struct Piece {
        Vec center,extent;
        float maximum;
        uint32_t since=0;
        int current=0,proposed=0;
    };
    struct Batch {
        uint64_t model;
        std::vector<Piece> items;
        DenseLevels pools;
    };
    std::unordered_map<uint64_t,Model> models;
    std::unordered_map<uint64_t,Batch> batches;
    std::array<float,12> last{};
    bool pending=false;

    Buffer library(Input data) {
        while (!data.empty()) {
            auto id=take<uint64_t>(data);
            if(data.empty()) {
                std::erase_if(batches,[&](auto &row){return row.second.model==id;});
                models.erase(id);
                break;
            }
            Model model;
            model.lo=take<Vec>(data); model.hi=take<Vec>(data);
            model.material=take<int>(data); model.flags=take<int>(data);
            model.optical=take<int>(data); model.ray=take<int>(data);
            int count=take<int>(data);
            require(count>0&&count<32,"invalid model levels");
            model.base=take<int>(data);
            model.resident=take<uint32_t>(data);
            for (int i=0;i<count;++i) {
                auto offset=take<uint64_t>(data);
                auto error=take<float>(data);
                auto bytes=take<uint32_t>(data);
                auto indices=take<uint32_t>(data);
                model.levels.push_back({offset,error,bytes,indices});
            }
            int joints=take<int>(data);
            for(int i=0;i<joints;++i) model.joints.push_back(take<std::array<float,10>>(data));
            models.insert_or_assign(id,std::move(model));
        }
        return {};
    }
    Buffer residency(Input data) {
        auto id=take<uint64_t>(data);
        auto bits=take<uint32_t>(data);
        models.at(id).resident=bits;
        pending=true;
        return {};
    }
    static void place(Piece &item,const Model &model,const Transform &pose) {
        item.center={};
        item.extent={};
        float axis[3]{};
        for (int k=0;k<3;k++) {
            item.center[k]=pose[k*4+3];
            for (int j=0;j<3;j++) {
                float x=pose[k*4+j];
                item.center[k]+=x*(model.lo[j]+model.hi[j])*.5f;
                item.extent[k]+=std::abs(x)*(model.hi[j]-model.lo[j])*.5f;
                axis[j]+=x*x;
            }
        }
        item.maximum=std::sqrt(std::max({axis[0],axis[1],axis[2]}));
    }
    Buffer articulate(Input data) {
        auto id=take<uint64_t>(data);
        auto slot=take<uint32_t>(data);
        auto pose=take<Transform>(data);
        auto it=batches.find(id);
        if (it==batches.end() || slot>=it->second.items.size()) return {};
        auto &batch=it->second;
        place(batch.items[slot],models.at(batch.model),pose);
        pending=true;
        return {};
    }
    Buffer attach(Input data) {
        auto id=take<uint64_t>(data);
        if (data.empty()) {batches.erase(id);return {};}
        auto &range=batches[id];
        range.model=take<uint64_t>(data);
        const auto &model=models.at(range.model);
        range.items.clear();
        while (!data.empty()) {
            auto pose=take<Transform>(data);
            take<std::array<float,4>>(data);
            Piece item{};
            item.current=item.proposed=model.base;
            place(item,model,pose);
            range.items.push_back(item);
        }
        range.pools.reset(model.levels.size(),model.base,range.items.size());
        pending=true;
        return {};
    }
    Buffer choose(Input data) {
        auto lens=take<decltype(last)>(data);
        auto now=take<uint32_t>(data);
        auto quota=take<int>(data);
        auto frustum=take<std::array<float,24>>(data);
        auto focus=take<std::array<float,4>>(data);
        Buffer changes;
        // The low five bits address a level in a single prototype. A
        // light-facing request must survive a camera-facing downgrade.
        std::unordered_map<uint64_t,float> requests;
        auto demand=[&](uint64_t id,int level,float score) {
            auto &best=requests[(id<<5)|uint64_t(level)];
            best=std::max(best,score);
        };
        last=lens;pending=false;
        for (auto &[id,batch]:batches) {
            const auto &model=models.at(batch.model);
            for (uint32_t index=0;index<batch.items.size();++index) {
                auto &item=batch.items[index];
                float depth=0,range2=0; bool selected=true,visible=true;
                for(int i=0;i<3;++i) {
                    depth+=(item.center[i]-lens[i])*lens[3+i]-std::abs(lens[3+i])*item.extent[i];
                    float gap=std::max(0.f,std::abs(focus[i]-item.center[i])-item.extent[i]);
                    range2+=gap*gap;
                    selected&=std::abs(lens[9+i]-item.center[i])<.51f+item.extent[i];
                }
                for(int j=0;j<24;j+=4) {
                    float dist=-frustum[j+3];
                    for(int i=0;i<3;++i) dist+=frustum[j+i]*item.center[i]-std::abs(frustum[j+i])*item.extent[i];
                    if (dist>0.f) {visible=false;break;}
                }
                float projected=lens[6]*item.maximum/3.2f;
                if(lens[8]==0.f) projected/=std::max(lens[7],depth);
                bool strict=selected || (model.flags&1);
                int k=item.current;
                while(k && model.levels[k].error*projected>(strict?.75f:1.2f)) --k;
                if(k==item.current) {
                    while(k+1<int(model.levels.size()) && model.levels[k+1].error*projected<(strict?.45f:.7f)) ++k;
                }
                if(!visible&&!selected) k=int(model.levels.size())-1;
                if((visible||selected)&&!(model.resident&(1u<<k))) {
                    auto score=(selected?10000.f:0.f)+(strict?2.f:1.f)*projected;
                    demand(batch.model,k,score);
                }
                if(range2<=focus[3]*focus[3]) {
                    // Angular size in local depth pages and the footprint of
                    // a secondary ray are independent of the view frustum.
                    float range=std::sqrt(range2);
                    auto light_level=[&](int level,float tolerance) {
                        while(level>0 && model.levels[level].error*item.maximum>tolerance) --level;
                        if(level!=model.base) demand(batch.model,level,(strict?85.f:32.f)/(1.f+range));
                    };
                    light_level(model.optical,strict?.003f:std::min(.045f,.018f+range*.004f));
                    light_level(model.ray,strict?.003f:std::min(.025f,.0032f+range*.01152f));
                }
                int desired=k;
                while(k<int(model.levels.size()) && !(model.resident&(1u<<k))) ++k;
                if(k==int(model.levels.size())) k=model.base;
                if (desired<item.current && k>item.current && model.resident&(1u<<item.current)) k=item.current;
                if(k!=item.proposed) { item.proposed=k;item.since=now; }
                if(k==item.current) continue;
                if(quota<=0 || (k>item.current && now-item.since<350 && model.resident&(1u<<item.current))) {pending=true;continue;}
                --quota;
                put(changes,id);
                batch.pools.move(changes,index,item.current,k);
                item.current=k;
            }
        }
        for(auto &[key,score]:requests) {
            put(changes,uint64_t(0));put(changes,key>>5);put(changes,uint32_t(key&31));put(changes,score);
            put(changes,uint32_t(0));put(changes,uint32_t(0));
        }
        return changes;
    }
};
}
