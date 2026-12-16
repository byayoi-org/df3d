#pragma once
#include "distance_field.hpp"
#include "sky_columns.hpp"
#include "scene_space.hpp"
#include "scene_instances.hpp"
#include "prototypes.hpp"
#include "geometry_error.hpp"

namespace scene {
struct World {
    Decoder decoder;
    std::shared_ptr<Catalog> catalog;
    std::shared_ptr<Materials> materials;
    uint64_t epoch=0;
    Table<Snapshot> active;
    Workers workers;
    Space space;
    SkyColumns sky;
    DistanceField field;
    Instances instances;
    Prototypes models;

    Buffer setup(Input data) {
        workers.stop();
        decoder.reset();
        catalog=std::make_shared<Catalog>();
        catalog->brushes=take<voxel::Brushes>(data);
        // As in Surface::solid, these samples stay inside after smoothing.
        auto solid=[](uint8_t density){return density>170;};
        catalog->solid_floor=std::ranges::all_of(catalog->brushes.soil,solid);
        catalog->solid_wall=std::ranges::all_of(catalog->brushes.rock,solid);
        auto &height=catalog->height;
        height.frequencies=take<decltype(height.frequencies)>(data);
        height.fields=take<decltype(height.fields)>(data);
        auto count=take<uint32_t>(data);
        require(count<=46,"invalid height table");
        for (uint32_t i=0;i<count;++i) height.maps.push_back(take<std::array<uint8_t,66*66>>(data));
        for (auto &mask:sky.masks) {
            require(data.size()>=65536,"opening pixels");
            mask.assign(data.begin(),data.begin()+65536);
            data=data.subspan(65536);
        }
        while (!data.empty()) catalog->types.push_back(take<Type>(data));
        reset({});
        return {uint8_t(workers.parallelism)};
    }
    Buffer permits(Input data) {workers.permits(take<int>(data)); return {};}
    Buffer feed(Input data) {return decoder.feed(*catalog,data);}
    Buffer disconnect(Input) {decoder.reset();return {};}
    Buffer reset(Input) {
        workers.clear();
        instances.groups.clear();models.batches.clear();
        active.clear(); sky.clear(); space=Space{}; field=DistanceField{};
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
            sky.dirty(edit.key);
            Key base{edit.key.x*16,edit.key.y*16,edit.key.z};
            for (int q=0;q<4;++q) if (edit.effects[q]&(Reveal|Occupancy|Surface|Material)) {
                auto p=base+Key{8*(q&1),8*(q>>1),0};
                field.dirty(p,p+Key{7,7,0});
            }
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
    // Only the visibility bits define the seal. Emit the exposed strips
    // between hidden and open cells, including cuts through a hidden volume.
    Buffer boundary(Input data) {
        int z=take<int>(data),low=take<int>(data),high=take<int>(data);
        int left=take<int>(data),top=take<int>(data),side=take<int>(data);
        std::vector<std::array<float,12>> poses;
        Occluders mesh;
        using Rows=std::array<uint16_t,16>;
        const Rows empty{};
        auto rows=[&](Key k)->const Rows& {
            auto it=active.find(k);
            return it==active.end()?empty:it->second->hidden;
        };
        for (int j=0;j<side;++j) for (int i=0;i<side;++i) {
            Key k{left+i,top+j,z};
            const auto &mask=rows(k);
            if (mask==empty) continue;
            for (auto d:steps) {
                bool cut=(d.z>0 && z==high)||(d.z<0 && z==low);
                const auto &other=cut?empty:rows(k+d);
                Rows exposed{};
                for (int y=0;y<16;++y) {
                    int adjacent=other[y];
                    if (d.x>0) adjacent=(mask[y]>>1)|(other[y]<<15);
                    if (d.x<0) adjacent=(mask[y]<<1)|(other[y]>>15);
                    if (d.y) {
                        int j=y+d.y;
                        adjacent=j<0||j>=16?other[j&15]:mask[j];
                    }
                    exposed[y]=mask[y]&~adjacent;
                }
                for (int y=0;y<16;++y) while (exposed[y]) {
                    int x=std::countr_zero(exposed[y]);
                    int w=d.x?1:std::countr_one(unsigned(exposed[y])>>x);
                    unsigned strip=((1u<<w)-1)<<x;
                    int h=1;
                    if (!d.y) while (y+h<16 && (exposed[y+h]&strip)==strip) ++h;
                    for (int j=0;j<h;++j) exposed[y+j]&=~strip;
                    float cx=k.x*16+x+.5f*(w+d.x),cy=z+.5f*(1+d.z)-voxel::slab_depth;
                    float cz=k.y*16+y+.5f*(h+d.y);
                    // Row-major transform of a unit XY quad with outward +Z.
                    poses.push_back({
                        float(d.x?0:w*(d.y?d.y:1)),0,float(d.x),cx,
                        0,float(!d.z),float(d.z),cy,
                        float(-d.x*h),float(-d.z*h),float(d.y),cz});
                    // The occluder ends at the exact same revealed holes
                    // and cut planes as the rendered seal.
                    float dx=d.x?0.f:w*.5f,dy=d.z?0.f:.5f,dz=d.y?0.f:h*.5f;
                    mesh.plane({cx-dx,cy-dy,cz-dz},{cx+dx,cy+dy,cz+dz});
                }
            }
        }
        if (poses.empty()) return {};
        Buffer out;
        put(out,uint32_t(poses.size()));
        append(out,poses);
        append(out,mesh.vertices);
        return out;
    }
    Buffer generate(Input data) {
        Job job{};
        job.key=take<Key>(data); job.ticket=take<int>(data);
        job.low=take<int>(data); job.high=take<int>(data); job.mask=take<int>(data); job.levels=std::clamp(take<int>(data),-2,2);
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
    Buffer fixtures(Input data) {
        space.fixtures(data);
        while (!data.empty()) {
            auto p=take<Key>(data); int flags=take<int>(data);
            if (flags) field.fittings[p]=flags;
            else field.fittings.erase(p);
            field.dirty(p,p);
            sky.dirty(p.block());
        }
        return {};
    }
    Buffer light_regions(Input data) {
        // Independent paired links for light, including transmissive windows.
        constexpr int size=64,area=size*size,count=3*area;
        require(data.size()==count*4,"light link lattice");
        std::vector<uint16_t> ids(count);
        int steps[]={1,-1,size,-size,area,-area};
        std::vector<int> frontier;
        uint16_t component=0;
        for(int i=0;i<count;++i) {
            if(ids[i]||!(data[i*4]&64)) continue;
            ids[i]=++component;
            frontier.push_back(i);
            while(!frontier.empty()) {
                int q=frontier.back();
                frontier.pop_back();
                for(int k=0;k<6;++k) {
                    int j=q+steps[k];
                    if(j<0||j>=count||ids[j]||(k<2&&j/size!=q/size)||(k>=2&&k<4&&j/area!=q/area)) continue;
                    if(!(data[q*4]&(1<<k))||!(data[j*4]&(1<<(k^1)))||!(data[j*4]&64)) continue;
                    ids[j]=component;
                    frontier.push_back(j);
                }
            }
        }
        Buffer out;append(out,ids);return out;
    }
    Buffer occupy(Input data) {field.occupy(data);return {};}
    Buffer columns(Input data) {return sky.advance(data,active,*catalog,field.fittings);}
    Buffer distances(Input data) {return field.advance(data,workers,active,catalog);}
    Buffer connect(Input data) {return space.connect(data);}
    Buffer view(Input data) {return space.view(data);}
    Buffer plan(Input data) {return space.plan(data);}
    Buffer work(Input data) {return space.residency.work(data);}
    Buffer library(Input data) {return models.library(data);}
    Buffer model_residency(Input data) {return models.residency(data);}
    Buffer attach(Input data) {return models.attach(data);}
    Buffer sculpture_error(Input data) {return SculptureSurface::measure(data);}
    Buffer articulate(Input data) {return models.articulate(data);}
    Buffer choose(Input data) {return models.choose(data);}
    Buffer ranges(Input data) {return instances.publish(data);}
};
inline World world;
using Function=Buffer(World::*)(Input);
struct Method {const char *name; Function fn;};
inline Method methods[]={
    {"permits",&World::permits},{"setup",&World::setup},{"feed",&World::feed},{"disconnect_stream",&World::disconnect},
    {"reset",&World::reset},{"close",&World::close},{"commit",&World::commit},
    {"pigments",&World::pigments},{"generate",&World::generate},{"cancel",&World::cancel},
    {"collect",&World::collect},{"light_regions",&World::light_regions},{"occupy",&World::occupy},{"fixtures",&World::fixtures},{"connect_regions",&World::connect},
    {"view",&World::view},{"plan",&World::plan},{"boundary",&World::boundary},
    {"library",&World::library},{"model_residency",&World::model_residency},{"attach",&World::attach},{"sculpture_error",&World::sculpture_error},{"articulate",&World::articulate},{"choose",&World::choose},
    {"columns",&World::columns},{"distances",&World::distances},{"ranges",&World::ranges},{"work",&World::work}
};
}
