#include <metal_stdlib>
using namespace metal;
// The source is assembled in framebuffer pixels, optics are expressed in points.
vertex float4 cover(uint i [[vertex_id]]) {
    return float4(i==1 ? 3.f:-1.f, i==2 ? 3.f:-1.f,0.f,1.f);
}
float gaussian(float x) {return exp(-x*x);}
float3 response(float w) {
    float3 q = (w-float3(.853,.508,.215))/float3(.184,.173,.190);
    return exp(-q*q)+float3(.25,0,0)*gaussian((w-.013)*10.f);
}
fragment float4 prismLens(float4 pos [[position]], constant float4 &params [[buffer(0)]],
                          constant float4 &bar [[buffer(1)]],
                          texture2d<float> plate [[texture(0)]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_zero, filter::linear, mip_filter::linear);
    float scale=params.z;
    float2 ext=params.xy*.5f, p=pos.xy/scale, q=p-ext;
    float2 corner=abs(q)-ext+params.w;
    float2 outside=max(corner,0.f);
    float h=params.w-length(outside)-min(max(corner.x,corner.y),0.f);
    float alpha=saturate(.5f+h*scale);
    if(alpha<=0.f) return 0.f;
    float2 uvScale=scale/float2(plate.get_width(),plate.get_height());
    float2 uv=(p+32.f)*uvScale;
    // Defocus the field under the controls; a small clear aperture at the rim.
    float3 ground=plate.sample(s,uv,level(log2(scale*8.f))).rgb;
    float3 ink=float3(.049,.049,.054)+.20f*ground;
    bool floating=bar.x>0.f;
    // Keep the live output legible as a second plane in the gap between
    // the breadcrumb and the tools. The falloff follows their layout.
    float gap=smoothstep(bar.y+4.f,bar.y+58.f,p.x)*(1.f-smoothstep(bar.z-46.f,bar.z,p.x));
    if(floating) {
        float shoulder=smoothstep(.30f,1.f,abs(q.y/ext.y));
        float lod=log2(scale*mix(5.8f,1.24f,gap));
        float3 details=plate.sample(s,uv,level(lod)).rgb;
        ink=float3(.054f,.055f,.061f)+details*mix(.175f,.37f,gap)
           +.055f*ground+.019f*shoulder;
    }
    float rim=floating ? 8.7f : 12.5f;
    if(h>=rim) return float4(ink,1.f);
    float2 n=sign(q)*(length(outside)>.0001f?normalize(outside):
                  (corner.x>corner.y ? float2(1,0):float2(0,1)));
    float t=saturate(h/rim);
    // Flatten the inner shoulder continuously so letters do not break at the join.
    float f=(1.f-t)*(1.f-smoothstep(.43f,1.f,t));
    float z=sqrt(max(.0001f,1.f-f*f));
    float3 N=normalize(float3(n*(f/z)*(.72f+.28f*f),1.f));
    float depth=(floating ? 1.41f : 1.64f)*rim*(.81f+.19f*z);
    float3 sum=0.f, norm=0.f;
    for(int k=0;k<12;k++){
        float w=(float(k)+.5f)/12.f;
        float3 weight=response(w);
        float index=1.66f+.67f*(.5f-w);
        float3 ray=refract(float3(0,0,-1),N,1.f/index);
        float2 offset=depth*ray.xy/max(.1f,-ray.z);
        // Integrate each wavelength across the projected pixel footprint.
        float2 rayUV=uv+offset*uvScale;
        float2 dx=n*uvScale*(.19f+.36f*f);
        float3 radiance=plate.sample(s,rayUV,level(.45f)).rgb;
        radiance+=.56f*(plate.sample(s,rayUV-dx,level(.45f)).rgb
                       +plate.sample(s,rayUV+dx,level(.45f)).rgb);
        sum+=weight*(radiance/2.12f);
        norm+=weight;
    }
    float2 v=q/ext;
    float2 axis=normalize(mix(n,v,.49f)+.00001f);
    float2 light=normalize(float2(-.61f,-.79f));
    float inc=dot(axis,light);
    float side=dot(axis,float2(-light.y,light.x));
    float shine=.13f+.54f*gaussian(side/.44f)+.46f*gaussian((side+.12f*inc)/.115f);
    if(floating) {
        // Grazing reflections on the long faces stay local to the ends.
        float face=dot(n,light);
        float lobe=gaussian((v.x+sign(face)*.78f)/.22f);
        shine=.12f+.26f*lobe+.43f*gaussian((v.x+sign(face)*.91f)/.043f)
             +.25f*gaussian(side/.21f);
    }
    float window=(1.f-smoothstep(.23f,.92f,t))*smoothstep(.0f,.11f,t);
    float3 c=mix(ink,float3(.045f)+(floating ? mix(.41f,.64f,gap) : .82f)*sum/norm,window);
    c+=shine*(.85f*gaussian((h-.48f)/.50f)+.091f*gaussian((h-1.75f)/1.65f)
               +.054f*gaussian((h-4.2f)/3.15f)*(1.f-smoothstep(.65f,1.f,t)));
    return float4(saturate(c)*alpha,alpha);
}

// The rail uses the same light and spectral response as the panel. The plane
// is translucent, so the actual AppKit text underneath stays live and sharp.
// Only the rolled edge in motion replaces pixels from the row strip.
fragment float4 railLens(float4 pos [[position]], constant float4 &params [[buffer(0)]],
                         constant float4 &travel [[buffer(1)]], texture2d<float> plate [[texture(0)]]) {
    constexpr sampler s(coord::pixel, address::clamp_to_edge, filter::linear);
    float scale=params.z, radius=params.w;
    float2 p=pos.xy/scale, ext=params.xy*.5f, q=p-ext;
    float2 corner=abs(q)-ext+radius;
    float2 outside=max(corner,0.f);
    float h=radius-length(outside)-min(max(corner.x,corner.y),0.f);
    float alpha=saturate(.5f+h*scale);
    if(alpha<=0.f) return 0.f;

    float2 n=sign(q)*(length(outside)>.0001f ? normalize(outside):
                  (corner.x>corner.y ? float2(1,0) : float2(0,1)));
    float2 v=q/ext;
    float2 axis=normalize(mix(n,v,.49f)+.00001f);
    float2 light=normalize(float2(-.61f,-.79f));
    float side=dot(axis,float2(-light.y,light.x));
    float glint=gaussian((side+.055f*dot(axis,light))/.19f);
    float shine=.065f+.27f*gaussian(side/.54f)+.48f*glint;
    float shell=shine*(.87f*gaussian((h-.44f)/.40f)+.12f*gaussian((h-1.22f)/.97f));
    float fill=.090f+.024f*gaussian((v.y+.95f)/.46f)+.023f*gaussian((v.y-.92f)/.26f);
    float a=fill+shell;
    float3 color=float3(.966f,.975f,1.f)*a;
    const float rim=5.4f;
    if (travel.z>0.f && h<rim) {
        float t=saturate(h/rim);
        float f=(1.f-t)*(1.f-smoothstep(.28f,1.f,t));
        float3 normal=float3(n*f,sqrt(max(.0001f,1.f-f*f)));
        float2 uv=pos.xy+travel.xy;
        float3 sum=0.f, norm=0.f;
        for(int k=0;k<9;k++) {
            float w=(float(k)+.5f)/9.f;
            float3 weights=response(w);
            float3 ray=refract(float3(0,0,-1),normal,1.f/(1.63f+.59f*(.5f-w)));
            float2 offset=5.6f*ray.xy/max(.1f,-ray.z);
            sum+=weights*plate.sample(s,uv+offset*scale).rgb;
            norm+=weights;
        }
        float strength=travel.z*(1.f-smoothstep(.54f,1.f,t));
        color+=strength*(1.f-a)*sum/norm;
        a+=strength*(1.f-a);
    }
    return float4(color,a)*alpha;
}
