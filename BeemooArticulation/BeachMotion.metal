#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Gently animates a painted beach background (see BeachMotionBackground.swift).
/// A mask image marks what moves: red = ocean, green = palm leaves and ferns, blue = the pirate ship.
/// Everything else (sky, sand, rocks) is left exactly as painted.
/// Distances are in pixels of the original background image; the image is drawn scaledToFill.
[[ stitchable ]] half4 beachMotion(float2 position, SwiftUI::Layer layer,
                                   float2 viewSize, float2 imageSize, float time,
                                   float4 ocean,   // strength, speed, sparkle, swell shading
                                   float4 palms,   // sway, speed, unused, unused
                                   float4 ship,    // bob, rock (degrees), speed, unused
                                   float4 geom,    // horizon y, shoreline y, ship pivot x, ship pivot y (image px)
                                   texture2d<half> mask, float anchorY) {
    // View point -> image pixel (scaledToFill; centered horizontally, anchored vertically)
    float k = max(viewSize.x / imageSize.x, viewSize.y / imageSize.y);
    float2 off = float2((viewSize.x - imageSize.x * k) * 0.5, (viewSize.y - imageSize.y * k) * anchorY);
    float2 P = (position - off) / k;
    float2 uv = P / imageSize;

    constexpr sampler s(address::clamp_to_edge, filter::linear);
    half4 m = mask.sample(s, uv);
    float mr = m.r, mg = m.g, mb = m.b;

    // Ocean: swells roll from the horizon toward the beach, tight far away and wide up close
    float hz = geom.x / imageSize.y, sh = geom.y / imageSize.y;
    float vr = (uv.y - hz) / (sh - hz);
    float v = clamp(vr, 0.0, 1.0);
    float onWater = 1.0 - smoothstep(0.93, 1.0, vr);
    float persp = 0.3 + 0.7 * v;
    float to = time * ocean.y;
    float ph = log(v + 0.06) * 13.0 - to * 1.5 + sin(uv.x * 5.0 + to * 0.25) * 0.6 + uv.x * 1.2;
    float swell = sin(ph);
    float chop = sin(uv.x * 70.0 + uv.y * 30.0 + to * 1.7) * 0.5 + sin(uv.x * 31.0 - uv.y * 55.0 + to * 1.2) * 0.5;
    float wash = sin(to * 0.8) * smoothstep(0.82, 1.0, v) * 1.6;
    float2 dOcean = float2(chop * 0.25, swell * 0.8 + chop * 0.25 + wash) * ocean.x * persp * mr;
    float shade = swell * ocean.w * 0.07 * persp * mr * onWater;

    // Palms and ferns: a soft breeze
    float tp = time * palms.y;
    float sway = sin(tp * 1.2 + uv.x * 3.0 + uv.y * 2.0) * 0.75 + sin(tp * 2.7 + uv.y * 11.0) * 0.25;
    float2 dPalm = float2(sway, 0.35 * cos(tp * 1.2 + uv.x * 3.0)) * palms.x * mg;

    // Ship: bobs and rocks around its waterline
    float ts = time * ship.z;
    float bob = ship.x * (sin(ts * 1.9) * 0.8 + sin(ts * 3.1 + 1.0) * 0.2);
    float ang = ship.y * (M_PI_F / 180.0) * sin(ts * 1.9 + 0.9);
    float2 piv = geom.zw;
    float2 q = P - piv;
    float ca = cos(ang), sa = sin(ang);
    float2 src = piv + float2(ca * q.x + sa * q.y, -sa * q.x + ca * q.y) + float2(0.0, bob);
    float2 dShip = (P - src) * mb;

    float2 d = (dOcean * (1.0 - mb) + dPalm + dShip) * k;   // back to view points
    float2 samplePos = clamp(position - d, float2(0.5), viewSize - 0.5);
    half4 col = layer.sample(samplePos);

    col.rgb *= half(1.0 + shade * (1.0 - mb));
    float sp = max(0.0, sin(uv.x * 150.0 + to * 0.6) * sin(ph * 3.0 + uv.x * 20.0));
    col.rgb += half(pow(sp, 14.0) * ocean.z * 0.55 * mr * persp * onWater * (1.0 - mb));
    return col;
}
