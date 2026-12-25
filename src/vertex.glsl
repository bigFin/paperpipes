#version 330 core
    // SPDX-License-Identifier: GPL-3.0-only
    layout(location=0) in vec3 position;
    layout(location=1) in vec3 normal;
    layout(location=2) in vec3 color;
    layout(location=3) in vec2 finish;
    layout(location=4) in float along;
    uniform vec3 bounds;
    uniform float aspect;
    uniform vec2 orbit;
    uniform vec2 elevation;
    out vec3 N, base, eye;
    out float audioAlong, pipeAlong;
    flat out vec2 surfaceFinish;
    void main(){
      // Fit the nearest face, not the center plane. The limiting axis
      // changes continuously with aspect. Near/far planes are 1 and 299.
      const float distanceToCenter=200.0;
      mat2 yaw=mat2(orbit.x,-orbit.y,orbit.y,orbit.x);
      vec2 extent=mat2(abs(orbit.x),abs(orbit.y),abs(orbit.y),abs(orbit.x))*bounds.xz;
      vec3 p=position;
      p.xz=yaw*p.xz;
      N=normal;
      N.xz=yaw*N.xz;
      float vertical=bounds.y;
      if(elevation.y!=0.0){
        mat2 pitch=mat2(elevation.x,elevation.y,-elevation.y,elevation.x);
        p.yz=pitch*p.yz;
        N.yz=pitch*N.yz;
        vec2 e=abs(elevation);
        vec2 yz=mat2(e.x,e.y,e.y,e.x)*vec2(bounds.y,extent.y);
        vertical=yz.x;
        extent.y=yz.y;
      }
      float depth=distanceToCenter-p.z;
      float focal=(distanceToCenter-extent.y)/max(vertical,extent.x/aspect);
      gl_Position=vec4(vec2(p.x/aspect,p.y)*focal,
                       (300.0*depth-598.0)/298.0,depth);
      base=color;
      eye=vec3(-p.xy,depth);
      surfaceFinish=finish;
      audioAlong=dot(position,vec3(0.071,0.089,-0.065));
      pipeAlong=along;
    }
