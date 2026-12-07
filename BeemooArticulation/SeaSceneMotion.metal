#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Gently animates the barrel-hop sea background (RiverHopScreenView), which is drawn through a
/// panning, zooming camera. Same look as beachMotion (BeachMotion.metal): a mask marks what moves
/// (red = ocean, green = palm leaves, blue = the pirate ship). Distances are in background pixels.
[[ stitchable ]] half4 seaSceneMotion(float2 position, SwiftUI::Layer layer,
                                      float4 cam,      // screen x/y of the camera anchor, camera x/y in image px
                                      float zoom,      // view points per image px
                                      float2 imageSize, float time,
                                      float4 ocean,    // strength, speed, sparkle, swell shading
                                      float4 palms,    // sway, speed, unused, unused
                                      float4 ship,     // bob, rock (degrees), speed, unused
                                      float4 geom,     // horizon y, bottom-of-water y, ship pivot x, ship pivot y
                                      texture2d<half> mask, float2 viewSize) {
    float2 P = (position - cam.xy) / zoom + cam.zw;      // view point -> image pixel
    float2 uv = P / imageSize;
    if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) { return layer.sample(position); }

    constexpr sampler s(address::clamp_to_edge, filter::linear);
    half4 m = mask.sample(s, uv);
    float mr = m.r, mg = m.g, mb = m.b;

    // Ocean: swells roll from the horizon toward the viewer, tight far away and wide up close
    float hz = geom.x / imageSize.y, sh = geom.y / imageSize.y;
    float v = clamp((uv.y - hz) / (sh - hz), 0.0, 1.0);
    float persp = 0.3 + 0.7 * v;
    float to = time * ocean.y;
    // Same waves as the beach, scaled so they look the same size on screen: the camera shows about a third
    // of this picture's width at once (the beach shows all of its picture), so horizontal frequencies are ~3.2x.
    float ph = log(v + 0.06) * 13.0 - to * 1.5 + sin(uv.x * 16.0 + to * 0.25) * 0.6 + uv.x * 3.8;
    float swell = sin(ph);
    float chop = sin(uv.x * 224.0 + uv.y * 51.0 + to * 1.7) * 0.5 + sin(uv.x * 99.0 - uv.y * 94.0 + to * 1.2) * 0.5;
    float2 dOcean = float2(chop * 0.25, swell * 0.8 + chop * 0.25) * ocean.x * persp * mr;
    float shade = swell * ocean.w * 0.07 * persp * mr;

    // Palms and ferns: a soft breeze
    float tp = time * palms.y;
    float sway = sin(tp * 1.2 + uv.x * 10.0 + uv.y * 3.4) * 0.75 + sin(tp * 2.7 + uv.y * 19.0) * 0.25;
    float2 dPalm = float2(sway, 0.35 * cos(tp * 1.2 + uv.x * 10.0)) * palms.x * mg;

    // Ship: bobs and rocks around its waterline
    float ts = time * ship.z;
    float bob = ship.x * (sin(ts * 1.9) * 0.8 + sin(ts * 3.1 + 1.0) * 0.2);
    float ang = ship.y * (M_PI_F / 180.0) * sin(ts * 1.9 + 0.9);
    float2 q = P - geom.zw;
    float ca = cos(ang), sa = sin(ang);
    float2 src = geom.zw + float2(ca * q.x + sa * q.y, -sa * q.x + ca * q.y) + float2(0.0, bob);
    float2 dShip = (P - src) * mb;

    float2 d = (dOcean * (1.0 - mb) + dPalm + dShip) * zoom;   // back to view points
    float2 samplePos = clamp(position - d, float2(0.5), viewSize - 0.5);
    half4 col = layer.sample(samplePos);

    col.rgb *= half(1.0 + shade * (1.0 - mb));
    // (No sparkle highlights: on this zoomed-in scene they read as rain drops. ocean.z is unused.)
    return col;
}
