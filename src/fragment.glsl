#version 330 core
    // SPDX-License-Identifier: GPL-3.0-only
    in vec3 N, base, eye;
    in float audioAlong, pipeAlong;
    flat in vec2 surfaceFinish;
    uniform vec2 resolution;
    uniform float removal;
    uniform int finishMode;
    uniform int wireframeMode;
    uniform int glowMode;
    uniform float uPulse, uPulsePhase;
    uniform float uAudioEnergy, uAudioKick;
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
    vec3 pulse(vec3 color, vec3 n, vec3 l){
      vec3 outColor=wireframeMode!=0 ? mix(color,max(color,base*0.92+vec3(0.08)),0.65) : color;
      if(glowMode!=0){
        vec3 v=normalize(eye);
        float peak=max(base.r,max(base.g,base.b));
        vec3 neon=mix(base,base/max(peak,0.15),0.45);
        if(wireframeMode!=0){
          float rim=pow(1.0-max(0.0,dot(n,v)),1.6);
          outColor=max(outColor,neon*(0.78+0.30*rim)+vec3(0.07));
        }else{
          float rim=pow(1.0-max(0.0,dot(n,v)),2.6);
          float spec=pow(max(0.0,dot(n,normalize(l+v))),18.0);
          outColor+=neon*(0.06+0.34*rim)+mix(neon,vec3(1.0),0.35)*(0.14*spec);
        }
      }
      if(uPulse>0.0){
        vec3 v=normalize(eye);
        float peak=max(base.r,max(base.g,base.b));
        vec3 vivid=mix(base,base/max(peak,0.15),0.55);
        float theta=pipeAlong*0.2617994-uPulsePhase;
        float wave=0.5+0.5*cos(theta);
        float packet=pow(wave,6.0);
        float wake=pow(0.5+0.5*cos(theta+0.42),4.0);
        float core=pow(wave,18.0);
        float rim=pow(1.0-max(0.0,dot(n,v)),2.0);
        float gain=uPulse*(1.0+uAudioEnergy*0.35+uAudioKick*1.15);
        vec3 ring=(vivid*(0.32*packet+0.14*wake+0.24*packet*rim)
                  +mix(vivid,vec3(1.0),0.42)*(0.30*core))*gain;
        outColor+=ring/(vec3(1.0)+0.45*ring);
      }
      if(uAudioEnergy==0.0 && uAudioKick==0.0) return outColor;
      vec3 v=normalize(eye);
      float streak=0.6+0.4*sin(audioAlong);
      float rim=pow(1.0-max(0.0,dot(n,v)),2.0);
      float shine=pow(max(0.0,dot(n,normalize(l+v))),12.0);
      return outColor+base*(uAudioEnergy*0.065+uAudioKick*(0.19+0.13*rim+0.19*shine))*streak;
    }
    void main(){
      if(removal>0.0){
        vec2 tile=floor(gl_FragCoord.xy/resolution*vec2(59,44));
        if(fract(sin(dot(tile,vec2(24.73,61.17)))*9231.7)<removal) discard;
      }
      vec3 n=normalize(N), l=normalize(vec3(3,3,5));
      float metal=surfaceFinish.x, rough=surfaceFinish.y;
      if(finishMode==1){
        float diffuse=max(0.0,dot(l,n));
        float fill=max(0.0,dot(normalize(vec3(-4,1,2)),n));
        float rim=pow(1.0-max(0.0,dot(n,normalize(eye))),2.5);
        vec3 ceramic=base*(0.32+0.53*diffuse+0.14*fill)+vec3(0.12,0.14,0.17)*rim;
        pixel=vec4(pulse(ceramic,n,l),1);
        return;
      }
      if(finishMode==2){
        metal=0.90;
        rough=clamp(0.15+rough*0.18,0.16,0.28);
      }
      if(metal<0.0){
        vec3 h=normalize(l+vec3(0,0,1));
        float lambert=max(0.0,dot(l,n));
        float shine=lambert>0.0 ? pow(max(0.0,dot(n,h)),32.0) : 0.0;
        pixel=vec4(pulse(base*(0.2+lambert)+vec3(.35,.32,.28)*shine,n,l),1);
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
      if(finishMode==2){
        float band=smoothstep(0.30,0.56,ray.y)*(1.0-smoothstep(0.70,0.89,ray.y));
        float rim=pow(1.0-max(0.0,dot(n,v)),4.0);
        lit=lit*0.77+band*(0.10+0.63*color)+rim*(0.12+0.31*color);
      }
      lit=lit/(1.0+lit);
      pixel=vec4(pulse(mix(lit*12.92,1.055*pow(lit,vec3(1.0/2.4))-0.055,step(0.0031308,lit)),n,l),1);
    }
