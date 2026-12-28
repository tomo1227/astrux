#include <CoreImage/CoreImage.h>

using namespace metal;

static float2 mapped(float2 point, float3 a, float3 b, float3 c) {
    float3 q = float3(point, 1.0f);
    return float2(dot(a, q), dot(b, q)) / dot(c, q);
}

static float2 distort(float2 point, float4 geometry) {
    float2 q = (point - geometry.xy) / geometry.z;
    return point + geometry.w * dot(q, q) * (point - geometry.xy);
}

static float2 undistort(float2 point, float4 geometry) {
    if (geometry.w == 0.0f) return point;
    float2 q = (point - geometry.xy) / geometry.z;
    float distortion = geometry.w * dot(q, q);
    float factor = 1.0f;
    for (int i = 0; i < 12; ++i) factor = 1.0f + distortion / (factor * factor);
    return geometry.xy + (point - geometry.xy) / factor;
}

static float sinc(float x) {
    float angle = x * 3.14159265f;
    return abs(x) < 0.00001f ? 1.0f : sin(angle) / angle;
}

static float tap(float x, float mode) {
    x = abs(x);
    if (x >= mode) return 0.0f;
    if (mode == 1.0f) return 1.0f - x;
    if (mode > 2.0f) return sinc(x) * sinc(x / mode);
    if (x < 1.0f) return ((1.5f * x - 2.5f) * x) * x + 1.0f;
    return ((-0.5f * x + 2.5f) * x - 4.0f) * x + 2.0f;
}

extern "C" {
namespace coreimage {

float4 sampleStack(sampler image, float3 ia, float3 ib, float3 ic, float3 fa, float3 fb, float3 fc,
                   float4 geometry, float scale, float mode, destination dest) {
    float2 target = dest.coord() / scale;
    // The base photo and the moved photo share the same lens distortion.
    float2 source = distort(mapped(undistort(target, geometry), ia, ib, ic), geometry);
    float2 base = floor(source - 0.5f) + 0.5f;
    float4 result = float4(0.0f);
    float total = 0.0f;
    if (mode == 0.0f) {
        for (int y = -2; y <= 2; ++y) {
            for (int x = -2; x <= 2; ++x) {
                float2 center = base + float2(x, y);
                float2 projected = distort(mapped(undistort(center, geometry), fa, fb, fc), geometry);
                float2 delta = abs(projected - target);
                float halfPixel = 0.5f / scale;
                float2 overlap = max(float2(0.0f), min(float2(0.4f), delta + halfPixel)
                    - max(float2(-0.4f), delta - halfPixel));
                float weight = overlap.x * overlap.y * scale * scale;
                result += image.sample(image.transform(center)) * weight;
            }
        }
        return result / max(1.0f, result.a);
    }
    float4 nearest = image.sample(image.transform(floor(source) + 0.5f));
    if (nearest.a < 0.999f) return float4(0.0f);
    float4 low = nearest;
    float4 high = nearest;
    for (int y = -3; y <= 4; ++y) {
        for (int x = -3; x <= 4; ++x) {
            float2 center = base + float2(x, y);
            float2 delta = center - source;
            float weight = tap(delta.x, mode) * tap(delta.y, mode);
            if (abs(weight) > 0.000001f) {
                float4 pixel = image.sample(image.transform(center));
                if (pixel.a > 0.999f) {
                    result += pixel * weight;
                    total += weight;
                    if (mode == 4.0f && (x == 0 || x == 1) && (y == 0 || y == 1)) {
                        low = min(low, pixel);
                        high = max(high, pixel);
                    }
                }
            }
        }
    }
    float4 value = abs(total) > 0.00001f ? result / total : nearest;
    return mode == 4.0f ? clamp(value, low, high) : value;
}

} // namespace coreimage
} // extern "C"
