#pragma once
#include "scene.hpp"

namespace scene {
// Dynamic sculptures have independently retopologized levels. Compare
// samples in both directions to catch a filled opening or a lost extremity.
struct SculptureSurface {
    using P=voxel::Point;
    struct Face { P a,b,c,center; };
    struct Box {
        P lo,hi;
        int start,end,left=-1,right=-1;
        float bound(const P &p) const {
            float d=0;
            for (int j=0;j<3;++j) {
                float x=p[j]-std::clamp(p[j],lo[j],hi[j]);
                d+=x*x;
            }
            return d;
        }
    };
    std::vector<Face> faces;
    std::vector<Box> nodes;
    static P center(P a,P b,P c) {
        return {(a[0]+b[0]+c[0])/3,(a[1]+b[1]+c[1])/3,(a[2]+b[2]+c[2])/3};
    }
    int build(int start,int end) {
        Box box{faces[start].a,faces[start].a,start,end};
        for (int i=start;i<end;++i)
            for (P p:{faces[i].a,faces[i].b,faces[i].c})
                for (int k=0;k<3;++k) {
                    box.lo[k]=std::min(box.lo[k],p[k]);
                    box.hi[k]=std::max(box.hi[k],p[k]);
                }
        if (end-start>8) {
            P size=voxel::delta3(box.hi,box.lo);
            int axis=int(std::max_element(size.begin(),size.end())-size.begin());
            int mid=(start+end)/2;
            std::nth_element(faces.begin()+start,faces.begin()+mid,faces.begin()+end,
                [axis](const Face &a,const Face &b){return a.center[axis]<b.center[axis];});
            box.left=build(start,mid);
            box.right=build(mid,end);
        }
        nodes.push_back(box);
        return int(nodes.size())-1;
    }
    explicit SculptureSurface(Input &data) {
        auto n=take<uint32_t>(data),count=take<uint32_t>(data);
        require(n && count && !(count%3) && uint64_t(n)*sizeof(P)+uint64_t(count)*4<=data.size(),"sculpture stream");
        std::vector<P> positions(n);
        for (auto &p:positions) p=take<P>(data);
        faces.reserve(count/3);
        for (uint32_t i=0;i<count;i+=3) {
            auto a=positions.at(take<uint32_t>(data));
            auto b=positions.at(take<uint32_t>(data));
            auto c=positions.at(take<uint32_t>(data));
            faces.push_back({a,b,c,center(a,b,c)});
        }
        build(0,int(faces.size()));
    }
    static float triangle(P p,const Face &f) {
        using namespace voxel;
        P e=delta3(f.b,f.a),w=delta3(f.c,f.a),u=delta3(p,f.a);
        P n=cross3(e,w);
        float area=dot3(n,n);
        if (area>1.e-26f) {
            float a=dot3(cross3(u,w),n), b=dot3(cross3(e,u),n);
            if (a>=0 && b>=0 && a+b<=area) {
                float h=dot3(n,u);
                return h*h/area;
            }
        }
        auto edge=[&](P a,P b) {
            auto d=delta3(b,a),r=delta3(p,a);
            float t=std::clamp(dot3(d,r)/std::max(1.e-26f,dot3(d,d)),0.f,1.f);
            for (int i=0;i<3;++i) r[i]-=t*d[i];
            return dot3(r,r);
        };
        return std::min({edge(f.a,f.b),edge(f.b,f.c),edge(f.c,f.a)});
    }
    float nearest(P p,int node,float best,float threshold) const {
        const auto &box=nodes[node];
        if (box.bound(p)>=best) return best;
        if (box.left<0) {
            for (int i=box.start;i<box.end && best>threshold;++i)
                best=std::min(best,triangle(p,faces[i]));
            return best;
        }
        int a=box.left,b=box.right;
        if (nodes[a].bound(p)>nodes[b].bound(p)) std::swap(a,b);
        best=nearest(p,a,best,threshold);
        return best<=threshold?best:nearest(p,b,best,threshold);
    }
    float directed(const SculptureSurface &target,float worst) const {
        auto measure=[&](P p){
            worst=std::max(worst,target.nearest(p,int(target.nodes.size())-1,1.e30f,worst));
        };
        for (const auto &f:faces) {
            measure(f.a); measure(f.b); measure(f.c); measure(f.center);
            for (auto [a,b]:{std::pair{f.a,f.b},std::pair{f.b,f.c},std::pair{f.c,f.a}})
                measure({(a[0]+b[0])*.5f,(a[1]+b[1])*.5f,(a[2]+b[2])*.5f});
        }
        return worst;
    }
    static Buffer measure(Input data) {
        SculptureSurface original(data);
        Buffer result;
        float worst=0;
        put(result,worst);
        while (!data.empty()) {
            SculptureSurface reduced(data);
            worst=original.directed(reduced,worst);
            worst=reduced.directed(original,worst);
            put(result,3.2f*std::sqrt(worst));
        }
        return result;
    }
};
}
