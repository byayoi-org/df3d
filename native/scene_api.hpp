#pragma once
#include "scene_jobs.hpp"
#include "scene_space.hpp"
#include "scene_instances.hpp"

namespace scene {
struct World {
    Decoder decoder;
    std::shared_ptr<Catalog> catalog;
    std::shared_ptr<Materials> materials;
    uint64_t epoch=0;
    Table<Snapshot> active;
    Workers workers;
    Space space;
    Instances instances;

    Buffer setup(Input data) {
        workers.stop();
        decoder.reset();
        catalog=std::make_shared<Catalog>();
        catalog->brushes=take<voxel::Brushes>(data);
        while (!data.empty()) catalog->types.push_back(take<Type>(data));
        reset({});
        return {1};
    }
    Buffer feed(Input data) {return decoder.feed(*catalog,data);}
    Buffer disconnect(Input) {decoder.reset();return {};}
    Buffer reset(Input) {
        workers.clear();
        instances.groups.clear();
        active.clear(); space=Space{};
        materials=std::make_shared<Materials>();
        materials->fill({255,255});
        epoch=0;
        return {};
    }
    Buffer close(Input) {workers.stop(); decoder.reset(); return reset({});}
    Buffer commit(Input data) {
        auto batch=decoder.consume(data);
        if (epoch!=batch.epoch) {reset({}); epoch=batch.epoch;}
        for (auto &edit:batch.edits) {
            if (edit.data) active[edit.key]=edit.data;
            else active.erase(edit.key);
            space.apply(edit,*catalog);
        }
        return {1};
    }
    Buffer pigments(Input data) {
        auto next=std::make_shared<Materials>(*materials);
        while (!data.empty()) {
            auto id=take<uint16_t>(data);
            require(id<next->size(),"invalid palette address");
            (*next)[id]=take<std::array<uint8_t,2>>(data);
        }
        materials=std::move(next);
        return {};
    }
    Buffer overview(Input data) {
        Buffer out;
        while (!data.empty()) {
            auto k=take<Key>(data);
            unsigned mask=take<unsigned>(data);
            auto it=active.find(k);
            if (it==active.end()) continue;
            const Page &page=*it->second;
            auto box=[&](const Footprint &r,float dx,float dy,float dz,float bottom,int cap,int side,int style,int id,float shiftX=0,float shiftZ=0) {
                float x=16*k.x+r.x+.5f*r.w,y=k.z+bottom,z=16*k.y+r.y+.5f*r.h;
                put(out,std::array<float,16>{dx,0,0,x+shiftX,0,dy,0,y,0,0,dz,z+shiftZ,
                    float(cap+32*(id&63)),float(side+32*(id>>6)),1.f,float(style)});
            };
            for (int q=0;q<4;++q) if (mask&(1u<<q)) {
                for (int j=page.ranges[q];j<page.ranges[q+1];++j) {
                    auto &r=page.outlines[j];
                    switch (r.shape) {
                        case 0: break;
                        case 2: box(r,r.w,1.24f,r.h,-.24f,r.cap,r.side,1024+r.hue,r.material);break;
                        case 3:
                            for (int i=0;i<2;++i) {
                                box(r,.14f,1,.5f,0,r.cap,r.side,0,r.material,-.43f+.86f*i);
                            }
                            box(r,1,.16f,.5f,.84f,r.cap,r.side,0,r.material);break;
                        case 4:
                            for (int i=0;i<4;++i) {
                                box(r,1,.25f,.25f,i*.25f,20,12,0,r.material,0,-.375f+.25f*i);
                            }
                            break;
                        case 5: box(r,1,.59f,1,.21f,4,4,0,0);break;
                        case 6: box(r,.38f,1,.38f,0,13,13,0,0);break;
                        default: box(r,r.w,.24f,r.h,-.24f,r.cap,r.side,256+r.hue,r.material);
                    }
                    if (r.liquid&7) box(r,r.w,.04f,r.h,.135f*(r.liquid&7)-.04f,9,9,r.liquid>7?2:1,0);
                }
            }
        }
        return out;
    }
    Buffer generate(Input data) {
        Job job{};
        job.key=take<Key>(data); job.ticket=take<int>(data);
        job.low=take<int>(data); job.high=take<int>(data); job.mask=take<int>(data); job.levels=std::clamp(take<int>(data),0,2);
        job.catalog=catalog; job.materials=materials;
        for (int z=-1;z<=1;++z) for (int y=-1;y<=1;++y) for (int x=-1;x<=1;++x) {
            auto it=active.find(job.key+Key{x,y,z});
            if (it!=active.end()) job.neighbours[13+x+3*y+9*z]=it->second;
        }
        auto count=take<int>(data);
        require(count>=0 && count<=972,"invalid organic cell count");
        for (int i=0;i<count;++i) {
            int slot=take<int>(data);
            require(slot>=0&&slot<972,"invalid organic cell");
            job.organic.emplace_back(slot,take<uint32_t>(data));
        }
        require(data.size()<=5*256*sizeof(voxel::Cut),"invalid relief");
        while (!data.empty()) job.relief.push_back(take<voxel::Cut>(data));
        workers.enqueue(std::move(job));
        return {};
    }
    Buffer cancel(Input data) {workers.cancel(take<int>(data));return {};}
    Buffer collect(Input) {return workers.collect();}
    Buffer fixtures(Input data) {space.fixtures(data);return {};}
    Buffer connect(Input data) {return space.connect(data);}
    Buffer view(Input data) {return space.view(data);}
    Buffer plan(Input data) {return space.plan(data);}
    Buffer ranges(Input data) {return instances.publish(data);}
};
inline World world;
using Function=Buffer(World::*)(Input);
struct Method {const char *name; Function fn;};
inline Method methods[]={
    {"setup",&World::setup},{"feed",&World::feed},{"disconnect_stream",&World::disconnect},
    {"reset",&World::reset},{"close",&World::close},{"commit",&World::commit},
    {"pigments",&World::pigments},{"generate",&World::generate},{"cancel",&World::cancel},
    {"collect",&World::collect},{"fixtures",&World::fixtures},{"connect_regions",&World::connect},
    {"overview",&World::overview},{"view",&World::view},{"plan",&World::plan},
    {"ranges",&World::ranges}
};
}
