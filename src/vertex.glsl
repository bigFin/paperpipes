#version 330 core
    // SPDX-License-Identifier: GPL-3.0-only
    layout(location=0) in vec3 position;
    layout(location=1) in vec3 normal;
    layout(location=2) in vec3 color;
    layout(location=3) in vec2 finish;
    uniform vec3 bounds;
    uniform float aspect;
    uniform vec2 orbit;
    out vec3 N, base, eye;
    flat out vec2 surfaceFinish;
    void main(){
      // Fit the nearest face, not the center plane. The limiting axis
      // changes continuously with aspect. Near/far planes are 1 and 299.
      const float distanceToCenter=200.0;
      mat2 yaw=mat2(orbit.x,-orbit.y,orbit.y,orbit.x);
      vec2 extent=mat2(abs(orbit.x),abs(orbit.y),abs(orbit.y),abs(orbit.x))*bounds.xz;
      vec3 p=position;
      p.xz=yaw*p.xz;
      float depth=distanceToCenter-p.z;
      float focal=(distanceToCenter-extent.y)/max(bounds.y,extent.x/aspect);
      gl_Position=vec4(vec2(p.x/aspect,p.y)*focal,
                       (300.0*depth-598.0)/298.0,depth);
      N=normal;
      N.xz=yaw*N.xz;
      base=color;
      eye=vec3(-p.xy,depth);
      surfaceFinish=finish;
    }
