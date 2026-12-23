#version 330 core
    // SPDX-License-Identifier: GPL-3.0-only
    in vec3 N, base, eye;
    flat in vec2 surfaceFinish;
    uniform vec2 resolution;
    uniform float removal;
    out vec4 pixel;
    vec3 ggx(vec3 color, vec3 n, vec3 v, vec3 l, float metal, float rough){
      vec3 h=normalize(v+l);
      float nl=max(dot(n,l),0.0), nv=max(dot(n,v),0.001);
      float nh=max(dot(n,h),0.0), vh=max(dot(v,h),0.0);
      float a2=pow(rough,4.0), d=nh*nh*(a2-1.0)+1.0;
      float distribution=a2/(3.14159*d*d);
      float k=pow(rough+1.0,2.0)/8.0;
      float visibility=1.0/(4.0*mix(nl,1.0,k)*mix(nv,1.0,k));
      vec3 f0=mix(vec3(0.04),color,metal);
      vec3 fresnel=f0+(1.0-f0)*pow(1.0-vh,5.0);
      vec3 diffuse=(1.0-fresnel)*(1.0-metal)*color/3.14159;
      return (diffuse+distribution*visibility*fresnel)*nl;
    }
    void main(){
      if(removal>0.0){
        vec2 tile=floor(gl_FragCoord.xy/resolution*vec2(59,44));
        if(fract(sin(dot(tile,vec2(24.73,61.17)))*9231.7)<removal) discard;
      }
      vec3 n=normalize(N), l=normalize(vec3(3,3,5));
      float metal=surfaceFinish.x, rough=surfaceFinish.y;
      if(metal<0.0){
        vec3 h=normalize(l+vec3(0,0,1));
        float lambert=max(0.0,dot(l,n));
        float shine=lambert>0.0 ? pow(max(0.0,dot(n,h)),32.0) : 0.0;
        pixel=vec4(base*(0.2+lambert)+vec3(.35,.32,.28)*shine,1);
        return;
      }
      vec3 color=mix(base/12.92,pow((base+0.055)/1.055,vec3(2.4)),step(0.04045,base));
      vec3 v=normalize(eye), ray=reflect(-v,n);
      // A soft studio reflection keeps the metal readable away from the key.
      float sky=smoothstep(-0.25-rough,0.8+rough,ray.y);
      vec3 ambient=color*(0.12+0.30*(1.0-metal))
                   +mix(vec3(0.04),color,metal)*mix(vec3(0.06,0.045,0.04),vec3(0.66,0.75,0.85),sky);
      vec3 lit=ambient+vec3(2.8,2.6,2.35)*ggx(color,n,v,l,metal,rough)
                      +vec3(0.58,0.79,1.15)*ggx(color,n,v,normalize(vec3(-4,1,2)),metal,max(rough,0.36));
      lit=lit/(1.0+lit);
      pixel=vec4(mix(lit*12.92,1.055*pow(lit,vec3(1.0/2.4))-0.055,step(0.0031308,lit)),1);
    }
