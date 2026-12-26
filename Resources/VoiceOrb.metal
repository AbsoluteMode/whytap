#include <metal_stdlib>
using namespace metal;

namespace {
float gaussian(float d) { return exp(-d*d); }

float3 violet(float a, float h) {
    float3 c = mix(float3(.101, .023, 1.30), float3(1.38, .074, .55), .5 + .5*sin(a));
    return mix(c, float3(.075, .44, 1.38), pow(saturate(cos(h)), 4.f)*.84);
}

// The same closed colour cycle as PaletteFlavor.google.gradientRingStops.
float3 google(float2 p) {
    const float3 colors[] = {
        float3(.26, .52, .96), float3(.92, .26, .21), float3(.98, .74, .02),
        float3(.20, .66, .33), float3(.26, .52, .96)
    };
    float segment = fract(atan2(p.y, p.x) / (2 * M_PI_F)) * 4;
    int i = clamp(int(segment), 0, 3);
    return mix(colors[i], colors[i + 1], fract(segment));
}

// Three woven ribbons. Vowels displace the folds, shorter attacks run
// along the filaments. Neither effect scales the surrounding view.
float3 strands(float2 p, float t, float v, float accent, float pixel) {
    float r = length(p);
    if (r <= .18 || r >= 1.51) return 0;
    float angle = atan2(p.y, p.x) + .20*sin(t) + .1*v;
    float width = .78 + .87*v;
    float weave = 2*angle + t + .34*sin(3*angle - t);
    float fold = 3*angle - 2*t;
    float pressure = v * (.87 + .36*accent);
    float bias = .766 + .048*sin(fold) + .03*cos(2*angle + t)
        + pressure*(.069*sin(fold + .56) + .045*cos(2*angle + t + .52))
        + .025*accent*sin(2*angle - 2*t);
    float3 shell = violet(2*angle - 1.6 + .5*sin(t), angle - 2.6 + .6*cos(t));
    float3 sum = shell*.048*(1 + 2.25*v)*gaussian((r - .78)/.295);
    for (int k = 0; k < 3; k++) {
        float f = float(k);
        float b = weave + f*2.0943951;
        float center = bias + width*(.13*sin(b) + .042*sin(fold + 2*f) + .047*v*cos(angle + 2*f - t));
        float bend = (.86 + .66*v)*(.156*cos(b + .56*sin(angle + t + f)) + .051*sin(3*angle + f + t));
        float twist = cos(3*angle + t + 2.3*f);
        float3 c = violet(2*angle - 1.66 + .6*sin(t) + .71*f, angle - 2.75 + .56*cos(t) + .62*f);
        float q = .52 + .48*cos(2*angle + .5*sin(t) + 2.4*f);
        float strength = (1 + .67*cos(b))*(.38 + q*.72)*(.54 + 1.69*v);
        float d = r - center;
        sum += c*(.078*(.78 + 1.22*v)*gaussian(d/.088)
            + .123*strength*gaussian(d/(.12 + abs(bend)*.9)));
        if (abs(d) > .47) continue;
        float3 lines = 0;
        for (int i = 0; i < 38; i++) {
            float u = float(i)/37;
            float s = 2*u - 1;
            float delta = d - bend*s - .070*twist*(s*s - .4) - .012*sin(9*u + 3*angle - t + f);
            float focus = .5 + .5*cos(6.2831853*u + fold + f);
            float hi = pow(focus, 5.f);
            float weight = (.55 + .45*cos(s*2.88))*(.44 + .84*hi);
            // Conserve the energy of strands thinner than one display pixel.
            float thick = .0024 + .0014*focus + .0009*v;
            float scale = length(float2(thick, .51*pixel));
            float ray = gaussian(delta/scale)*thick/scale;
            float diff = gaussian(delta/.038);
            float3 dye = mix(c, shell, .5 + .49*s);
            lines += (dye + .36*hi*float3(.75, .55, 1))*weight*(ray*1.52 + .063*diff);
            if (i == 2 || i == 37) lines += dye*(ray*.92 + .061*diff);
        }
        sum += lines*strength;
    }
    return sum*smoothstep(.18f, .54f, r);
}
}

// SwiftUI shape style. motion = phase, energy, accent, processing angle.
// surface = radius (points), display scale, palette (0 agent, 1 silver, 2 dark, 3 Google).
[[ stitchable ]] half4 voiceThreads(float2 position, float4 bounds, float4 motion, float3 surface) {
    float2 p = (position - bounds.xy - bounds.zw*.5)/surface.x;
    float r = length(p);
    float c = cos(motion.w), s = sin(motion.w);
    p = float2(c*p.x + s*p.y, s*p.x - c*p.y);
    float3 light = strands(p, motion.x, motion.y, motion.z, 1/(surface.x*surface.y));
    if (surface.z > .5) {
        light = dot(light, float3(.26, .54, .2))*float3(1.42, 1.49, 1.58);
    }
    float3 rgb = pow(1 - exp(-max(light, 0.f)), float3(.56)) * (1 - smoothstep(1.20f, 1.51f, r));
    // Premultiplied alpha keeps the core opaque and the outer glow transparent.
    float alpha = max(1 - smoothstep(.69f, 1.18f, r), max3(rgb.x, rgb.y, rgb.z));
    if (surface.z > 2.5) rgb *= google(p);
    else if (surface.z > 1.5) rgb = alpha - rgb;
    return half4(half3(rgb), half(alpha));
}
