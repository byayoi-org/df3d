#pragma once
#include "voxel_surface.hpp"

namespace voxel {
inline float dot3(Point a,Point b) {return a[0]*b[0]+a[1]*b[1]+a[2]*b[2];}
inline Point delta3(Point a,Point b) {return {a[0]-b[0],a[1]-b[1],a[2]-b[2]};}
inline Point cross3(Point a,Point b) {
    return {a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]};
}
inline Point unit3(Point n) {
    float len=std::sqrt(std::max(dot3(n,n),1.e-16f));
    return {n[0]/len,n[1]/len,n[2]/len};
}

// Dissolve only complete planar fans in the current 8x8 ownership
// domain. A fan on a window, material boundary, stair, cut or open edge
// cannot form a closed ring. Keep its original points for the adjoining
// level. Long flat spans can then share two end vertices, with triangles
// fanning out to every finer sample along the common boundary.
inline void merge_planes(Mesh &mesh) {
    using I=uint32_t;
    auto &idx=mesh.indices;
    auto &v=mesh.vertices;
    std::vector<std::vector<I>> incident(v.size());
    std::vector<uint8_t> touched(v.size());
    for (int pass=0;pass<10;++pass) {
        for (auto &r:incident) r.clear();
        for (I i=0;i<idx.size();++i) incident[idx[i]].push_back(i);
        std::fill(touched.begin(),touched.end(),0);
        bool changed=false;
        for (I center=0;center<v.size();++center) {
            auto &fan=incident[center];
            if (fan.size()<3||fan.size()>48||touched[center]||uint32_t(mesh.styles[center][3])&mask_contact) continue;
            std::array<I,48> left{},right{};
            bool legal=true;
            Point normal{};
            for (size_t j=0;j<fan.size();++j) {
                I at=fan[j],base=at-at%3;
                I a=left[j]=idx[base+(at+1)%3],b=right[j]=idx[base+(at+2)%3];
                if (touched[a]||touched[b]||mesh.styles[center]!=mesh.styles[a]||mesh.styles[center]!=mesh.styles[b]||
                    dot3(mesh.normals[center],mesh.normals[a])<.9995f) {legal=false;break;}
                Point n=unit3(cross3(delta3(v[a],v[center]),delta3(v[b],v[center])));
                if (!j) normal=n;
                if (dot3(normal,n)<.999999f||std::abs(dot3(normal,delta3(v[a],v[center])))>1.e-5f) {legal=false;break;}
            }
            if (!legal) continue;
            for (size_t j=0;j<fan.size();++j) {
                auto end=left.begin()+fan.size();
                if (std::count(left.begin(),end,right[j])!=1||std::count(left.begin(),end,left[j])!=1) {legal=false;break;}
            }
            if (!legal) continue;
            I winner=center;
            float best=0;
            for (size_t i=0;i<fan.size();++i) {
                I vertex=left[i];
                float quality=1;
                for (size_t j=0;j<fan.size();++j) {
                    if (left[j]==vertex||right[j]==vertex) continue;
                    auto a=delta3(v[left[j]],v[vertex]),b=delta3(v[right[j]],v[vertex]);
                    float area=dot3(normal,cross3(a,b));
                    quality=std::min(quality,area/std::max(1.e-10f,dot3(a,a)+dot3(b,b)));
                }
                if (quality>best+.0001f) {winner=vertex;best=quality;}
            }
            if (winner==center) continue;
            changed=true;
            for (auto at:fan) {
                idx[at]=winner;
                touched[idx[at-at%3+(at+1)%3]]=1;
            }
        }
        if (!changed) break;
        size_t n=0;
        for (size_t i=0;i<idx.size();i+=3) {
            I a=idx[i],b=idx[i+1],c=idx[i+2];
            if (a!=b&&b!=c&&c!=a) {idx[n++]=a;idx[n++]=b;idx[n++]=c;}
        }
        idx.resize(n);
    }
}

// Collapse an independent set of edges per round. The link condition keeps
// tunnels open. A border vertex may absorb a neighbour but never moves, so a
// full-detail child and either parent always have identical boundary loops.
inline float simplify(Mesh &m,int tier) {
    merge_planes(m);
    using Index=uint32_t;
    struct Ring {
        std::vector<Index> faces,neighbours;
        bool locked=false,used=false;
    };
    const float tolerance=tier==-1?.034f:.078f;
    const float radius=tier==-1?.5f:1.f;
    std::vector<Ring> rings(m.vertices.size());
    std::vector<float> error(rings.size());
    float maximum=0;
    auto &idx=m.indices;
    auto &point=m.vertices;
    for (int pass=0;pass<(tier==-1?10:16);++pass) {
        for (auto &r:rings) {
            r.faces.clear(); r.neighbours.clear();
            r.used=r.locked=false;
        }
        for (Index f=0;f<idx.size();f+=3) for (int j=0;j<3;++j) {
            auto &r=rings[idx[f+j]];
            r.faces.push_back(f);
            for (int k=1;k<=2;++k) {
                Index n=idx[f+(j+k)%3];
                if (std::find(r.neighbours.begin(),r.neighbours.end(),n)==r.neighbours.end())
                    r.neighbours.push_back(n);
            }
        }
        for (Index v=0;v<rings.size();++v) {
            auto &r=rings[v];
            r.locked=r.faces.size()!=r.neighbours.size()||r.faces.size()<4||
                     (uint32_t(m.styles[v][3])&mask_contact);
            for (auto w:r.neighbours)
                if (m.styles[v]!=m.styles[w]||dot3(m.normals[v],m.normals[w])<.84f) r.locked=true;
        }
        bool changed=false;
        for (Index v=0;v<rings.size();++v) {
            auto &r=rings[v];
            if (r.used||r.locked) continue;
            Index best=v;
            float cost=1e9f,new_error=0;
            for (Index w:r.neighbours) {
                auto &other=rings[w];
                if (other.used) continue;
                auto d=delta3(point[v],point[w]);
                float length=dot3(d,d);
                if (length>radius*radius) continue;
                float e=std::max(std::abs(dot3(d,m.normals[v])),std::abs(dot3(d,m.normals[w])));
                if (e+error[v]>tolerance) continue;
                int common=0;
                for (Index a:r.neighbours)
                    common+=std::find(other.neighbours.begin(),other.neighbours.end(),a)!=other.neighbours.end();
                if (common!=2) continue;
                bool valid=true;
                for (auto f:r.faces) {
                    int j=idx[f]==v?0:idx[f+1]==v?1:2;
                    auto a=idx[f+(j+1)%3],b=idx[f+(j+2)%3];
                    if (a==w||b==w) continue;
                    Point u=delta3(point[a],point[b]);
                    Point prev=cross3(u,delta3(point[v],point[b]));
                    Point next=cross3(u,delta3(point[w],point[b]));
                    if (dot3(prev,next)<=.12f*dot3(prev,prev)||
                        dot3(prev,next)<.88f*std::sqrt(dot3(prev,prev)*dot3(next,next))) {
                        valid=false; break;
                    }
                    e=std::max(e,std::abs(dot3(unit3(prev),d)));
                }
                float score=e+.012f*length+.03f*(1.f-dot3(m.normals[v],m.normals[w]));
                if (valid&&e+error[v]<=tolerance&&score<cost) {
                    cost=score; best=w; new_error=e+error[v];
                }
            }
            if (best==v) continue;
            changed=true; r.used=true;
            for (auto w:r.neighbours) rings[w].used=true;
            for (auto w:rings[best].neighbours) rings[w].used=true;
            for (auto f:r.faces) for (int j=0;j<3;++j) if (idx[f+j]==v) idx[f+j]=best;
            error[best]=std::max(error[best],new_error);
            maximum=std::max(maximum,new_error);
        }
        if (!changed) break;
        Index out=0;
        for (Index f=0;f<idx.size();f+=3) {
            auto a=idx[f],b=idx[f+1],c=idx[f+2];
            if (a!=b&&b!=c&&c!=a) {idx[out++]=a;idx[out++]=b;idx[out++]=c;}
        }
        idx.resize(out);
    }
    return maximum;
}

struct Elevation {
    struct Field {float slot,width,amplitude,bias;};
    std::array<float,23> frequencies;
    std::array<Field,46> fields;
    std::vector<std::array<uint8_t,66*66>> maps;

    float sample(int layer,int axis,double u,double v) const {
        if (layer>=23||layer==15) return 0;
        auto [slot,width,gain,bias]=fields[layer*2+axis];
        if (!width||size_t(slot)>=maps.size()) return 0;
        auto wrap=[&](double x){x*=frequencies[layer];return float((x-std::floor(x))*width+.5);};
        float x=wrap(u),y=wrap(v);
        auto p=&maps[int(slot)][int(y)*66+int(x)];
        return (std::lerp(std::lerp(float(p[0]),float(p[1]),x-int(x)),
                          std::lerp(float(p[66]),float(p[67]),x-int(x)),y-int(y))/255.f-bias)*gain;
    }
    void apply(Mesh &mesh,Coord origin) const {
        for (size_t i=0;i<mesh.vertices.size();++i) {
            auto &p=mesh.vertices[i];
            auto n=mesh.normals[i];
            const auto style=mesh.styles[i];
            auto flags=uint32_t(style[3]);
            if (flags>>16) continue;
            double x=origin[0]+double(p[0]),y=origin[1]+double(p[1]),z=origin[2]+double(p[2]);
            float top=std::clamp((std::abs(n[1])-.36f)/.58f,0.f,1.f);
            top*=top*(3-2*top);
            float w1=(flags&255)/256.f,w2=((flags>>8)&255)/256.f;
            float weights[]={1-w1-w2,w1,w2};
            float shift=0,heights[3]{};
            for (int k=0;k<3;++k) {
                auto code=uint32_t(style[k]);
                if (!weights[k]||(code&stone_detail)) continue;
                int cap=code&31,side=(code>>5)&31;
                bool cover=(cap>=2&&cap<=5)||(cap==1&&(side==0||side==9));
                float w=cover&&n[1]<0?0:top;
                bool underside=-n[1]>=std::max(std::abs(n[0]),std::abs(n[2]));
                double u=std::abs(n[0])>std::abs(n[2])?(n[0]>0?z:-z):(n[2]>0?-x:x);
                heights[k]=std::lerp(sample(side,1,underside?x:u,underside?z:-y),sample(cap,0,x,z),w);
            }
            // Normalize height-weighted coverage once for both raster and ray samples.
            if (w1 || w2) {
                float sum=0;
                for (int k=0;k<3;++k) sum+=weights[k]*=std::clamp(1.f+heights[k]*34.f,.28f,1.85f);
                int a=std::lround(weights[1]*256.f/sum), b=std::lround(weights[2]*256.f/sum);
                a=std::min(a,255); b=std::min({b,255,256-a});
                mesh.styles[i][3]=float((flags&~65535u)|(a+b*256));
                weights[1]=a/256.f;weights[2]=b/256.f;weights[0]=1-weights[1]-weights[2];
            }
            for (int k=0;k<3;++k) shift+=weights[k]*heights[k];
            shift=std::clamp(shift,-.022f,.022f);
            if (n[1]>.94f) shift=std::clamp(shift,-.003f,.003f);
            for (int j=0;j<3;++j) p[j]+=shift*n[j];
        }
    }
};
}
