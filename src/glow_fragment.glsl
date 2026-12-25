#version 330 core
// SPDX-License-Identifier: GPL-3.0-only
in vec2 uv;
uniform sampler2D source;
uniform sampler2D bloomNear;
uniform sampler2D bloomMid;
uniform sampler2D bloomFar;
uniform vec2 texel;
uniform vec2 nearTexel;
uniform vec2 midTexel;
uniform vec2 farTexel;
uniform int stage;
uniform int wireframeMode;
out vec4 pixel;
vec3 extract(vec3 c){
  if(wireframeMode!=0) return c;
  float b=max(c.r,max(c.g,c.b));
  float knee=smoothstep(0.30,0.88,b);
  return c*(0.15+0.85*knee);
}
vec3 tent(sampler2D tex, vec2 p, vec2 d){
  vec3 sum=texture(tex,p).rgb*4.0;
  sum+=texture(tex,p+vec2(d.x,0.0)).rgb*2.0;
  sum+=texture(tex,p-vec2(d.x,0.0)).rgb*2.0;
  sum+=texture(tex,p+vec2(0.0,d.y)).rgb*2.0;
  sum+=texture(tex,p-vec2(0.0,d.y)).rgb*2.0;
  sum+=texture(tex,p+d).rgb;
  sum+=texture(tex,p-d).rgb;
  sum+=texture(tex,p+vec2(d.x,-d.y)).rgb;
  sum+=texture(tex,p+vec2(-d.x,d.y)).rgb;
  return sum*(1.0/16.0);
}
vec3 tentExtract(sampler2D tex, vec2 p, vec2 d){
  vec3 sum=extract(texture(tex,p).rgb)*4.0;
  sum+=extract(texture(tex,p+vec2(d.x,0.0)).rgb)*2.0;
  sum+=extract(texture(tex,p-vec2(d.x,0.0)).rgb)*2.0;
  sum+=extract(texture(tex,p+vec2(0.0,d.y)).rgb)*2.0;
  sum+=extract(texture(tex,p-vec2(0.0,d.y)).rgb)*2.0;
  sum+=extract(texture(tex,p+d).rgb);
  sum+=extract(texture(tex,p-d).rgb);
  sum+=extract(texture(tex,p+vec2(d.x,-d.y)).rgb);
  sum+=extract(texture(tex,p+vec2(-d.x,d.y)).rgb);
  return sum*(1.0/16.0);
}
void main(){
  if(stage==0){
    pixel=vec4(tentExtract(source,uv,texel*1.25),1.0);
    return;
  }
  if(stage==1){
    pixel=vec4(tent(source,uv,texel*1.35),1.0);
    return;
  }
  vec3 scene=texture(source,uv).rgb;
  vec3 nearGlow=tent(bloomNear,uv,nearTexel*1.25);
  vec3 midGlow=tent(bloomMid,uv,midTexel*1.25);
  vec3 farGlow=tent(bloomFar,uv,farTexel*1.25);
  if(wireframeMode!=0){
    // Keep fine lines readable where many illuminated edges overlap.
    vec3 glow=nearGlow*0.42+midGlow*0.43+farGlow*0.45;
    pixel=vec4(scene+(1.0-scene)*(1.0-exp(-glow)),1.0);
    return;
  }
  vec3 glow=nearGlow*0.24+midGlow*0.30+farGlow*0.36;
  vec3 combined=scene+glow;
  vec3 mapped=combined/(vec3(1.0)+max(vec3(0.0),combined-vec3(0.75))*0.55);
  pixel=vec4(min(mapped,vec3(1.0)),1.0);
}
