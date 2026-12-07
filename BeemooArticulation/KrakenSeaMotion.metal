#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Gently moves the open sea in Scare Off the Kraken (KrakenScreenView), the same look as the barrel-hop sea
/// (SeaSceneMotion.metal): swells rolling from the horizon toward the viewer, a little chop, and a soft light/shade
/// ripple. It is applied with exactly the same settings to the sea and to every cut-out piece of sea drawn in front
/// of the tentacles, the head and the ship, so they all move together and stay lined up. Only below the horizon moves.
/// Distances are in world units (pixels of the original 1672x941 sea picture).
[[ stitchable ]] half4 krakenSea(float2 position, SwiftUI::Layer layer,
                                 float4 cam,      // camera x, camera y (world), zoom (points per world px), time
                                 float4 ocean,    // strength (world px), speed, light/shade ripple, unused
                                 float4 geom,     // horizon y, near-water y, reference width, reference height
                                 float2 viewSize) {
    float2 W = cam.xy + position / cam.z;                 // screen point -> world point
    float hz = geom.x;
    float v = clamp((W.y - hz) / (geom.y - hz), 0.0, 1.0); // 0 at the horizon, 1 up close
    float water = smoothstep(hz + 3.0, hz + 16.0, W.y);    // nothing above the horizon moves (sky, island)
    float persp = 0.3 + 0.7 * v;
    float t = cam.w * ocean.y;
    float ux = W.x / geom.z, uy = W.y / geom.w;
    float ph = log(v + 0.06) * 13.0 - t * 1.5 + sin(ux * 5.0 + t * 0.25) * 0.6 + ux * 1.2;
    float swell = sin(ph);
    float chop = sin(ux * 70.0 + uy * 51.0 + t * 1.7) * 0.5 + sin(ux * 31.0 - uy * 94.0 + t * 1.2) * 0.5;
    float2 d = float2(chop * 0.25, swell * 0.8 + chop * 0.25) * ocean.x * persp * water;
    float shade = swell * ocean.z * 0.07 * persp * water;

    float2 samplePos = clamp(position - d * cam.z, float2(0.5), viewSize - 0.5);
    half4 col = layer.sample(samplePos);
    col.rgb *= half(1.0 + shade);
    return col;
}
