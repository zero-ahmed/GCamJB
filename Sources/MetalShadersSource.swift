import Foundation

/// Runtime-compiled Metal Shading Language source so GCamJB builds cleanly with
/// Theos on Linux without requiring Apple's macOS-only `metal` CLI compiler.
enum MetalShadersSource {
    static let librarySource = """
    #include <metal_stdlib>
    using namespace metal;

    struct PreviewParams {
        int colorProfile;      // 0=Natural, 1=Vibrant, 2=Film, 3=BW, 4=Flat
        int showZebras;
        int showFocusPeaking;
        float shadows;         // -1..1
        float highlights;      // -1..1
        float sharpen;         // 0..1
        float zebraThreshold;  // ~0.94
        float peakingThreshold;// ~0.18
        float time;
        float pad0;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut fullscreenVertex(uint vid [[vertex_id]]) {
        const float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        const float2 texCoords[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(positions[vid], 0.0, 1.0);
        out.texCoord = texCoords[vid];
        return out;
    }

    static float luma(float3 c) {
        return dot(c, float3(0.2126, 0.7152, 0.0722));
    }

    static float3 applyShadowsHighlights(float3 c, float shadows, float highlights) {
        float y = clamp(luma(c), 0.0, 1.0);
        float shadowMask = pow(1.0 - y, 2.2);
        float highlightMask = pow(y, 2.2);
        float gain = 1.0 + shadows * shadowMask * 0.85 + highlights * highlightMask * 0.65;
        return clamp(c * max(gain, 0.15), 0.0, 1.0);
    }

    static float3 applyColorProfile(float3 c, int profile) {
        if (profile == 1) {
            // Vibrant (punchy GCam look)
            float y = luma(c);
            c = mix(float3(y), c, 1.24);
            c = smoothstep(float3(0.0), float3(1.0), c * 1.03);
            return clamp(c, 0.0, 1.0);
        } else if (profile == 2) {
            // Leica / Film (subtle warm highlights, rich shadows, gentle matte black)
            float y = luma(c);
            c = mix(float3(y), c, 1.06);
            c = pow(max(c, 0.0001), float3(1.02, 1.0, 0.96));
            c = 0.025 + c * 0.95;
            return clamp(c, 0.0, 1.0);
        } else if (profile == 3) {
            // Monochrome B&W with classic S-curve
            float y = luma(c);
            y = smoothstep(0.02, 0.98, y);
            return float3(y);
        } else if (profile == 4) {
            // Flat / Pseudo-Log profile for video grading
            return clamp(pow(max(c, 0.0001), float3(0.68)) * 0.92 + 0.04, 0.0, 1.0);
        }
        return c;
    }

    fragment float4 previewFragment(
        VertexOut in [[stage_in]],
        texture2d<float> inputTex [[texture(0)]],
        constant PreviewParams& params [[buffer(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        float2 uv = in.texCoord;
        float2 texel = 1.0 / float2(inputTex.get_width(), inputTex.get_height());

        float3 color = inputTex.sample(s, uv).rgb;
        color = applyShadowsHighlights(color, params.shadows, params.highlights);
        color = applyColorProfile(color, params.colorProfile);

        // Optional Focus Peaking via Sobel edge gradient
        if (params.showFocusPeaking != 0) {
            float tl = luma(inputTex.sample(s, uv + float2(-texel.x, -texel.y)).rgb);
            float t  = luma(inputTex.sample(s, uv + float2(0.0,      -texel.y)).rgb);
            float tr = luma(inputTex.sample(s, uv + float2( texel.x, -texel.y)).rgb);
            float l  = luma(inputTex.sample(s, uv + float2(-texel.x,  0.0)).rgb);
            float r  = luma(inputTex.sample(s, uv + float2( texel.x,  0.0)).rgb);
            float bl = luma(inputTex.sample(s, uv + float2(-texel.x,  texel.y)).rgb);
            float b  = luma(inputTex.sample(s, uv + float2(0.0,       texel.y)).rgb);
            float br = luma(inputTex.sample(s, uv + float2( texel.x,  texel.y)).rgb);
            float gx = -tl - 2.0 * l - bl + tr + 2.0 * r + br;
            float gy = -tl - 2.0 * t - tr + bl + 2.0 * b + br;
            float mag = length(float2(gx, gy));
            if (mag > params.peakingThreshold) {
                color = mix(color, float3(0.0, 0.95, 0.85), clamp((mag - params.peakingThreshold) * 3.0, 0.0, 0.9));
            }
        }

        // Optional Zebra Overexposure Stripes
        if (params.showZebras != 0) {
            float y = luma(color);
            if (y >= params.zebraThreshold) {
                float stripe = fmod(floor(in.position.x + in.position.y + params.time * 18.0), 12.0);
                if (stripe < 5.0) {
                    color = mix(color, float3(1.0, 0.15, 0.1), 0.72);
                }
            }
        }

        return float4(color, 1.0);
    }

    // 256-bin luminance histogram compute kernel (sampled every 4px for low overhead on A10/A11)
    kernel void computeHistogram(
        texture2d<float, access::read> tex [[texture(0)]],
        device atomic_uint* bins [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint x = gid.x * 4;
        uint y = gid.y * 4;
        if (x >= tex.get_width() || y >= tex.get_height()) return;
        float3 c = tex.read(uint2(x, y)).rgb;
        uint idx = uint(clamp(luma(c), 0.0, 1.0) * 255.0);
        atomic_fetch_add_explicit(&bins[idx], 1u, memory_order_relaxed);
    }

    // HDR+ Seed Accumulator directly on GPU (eliminates 24MB CPU Float16 upload)
    kernel void hdrPlusSeed(
        texture2d<float, access::read> refTex [[texture(0)]],
        texture2d<float, access::write> accumTex [[texture(1)]],
        texture2d<float, access::write> weightTex [[texture(2)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= refTex.get_width() || gid.y >= refTex.get_height()) return;
        accumTex.write(refTex.read(gid), gid);
        weightTex.write(float4(1.0, 0.0, 0.0, 1.0), gid);
    }

    // HDR+ Robust Temporal Merge (rejects moving/ghosted pixels via weighted L1 distance)
    kernel void hdrPlusRobustMerge(
        texture2d<float, access::read> refTex [[texture(0)]],
        texture2d<float, access::read> altTex [[texture(1)]],
        texture2d<float, access::read_write> accumTex [[texture(2)]],
        texture2d<float, access::read_write> weightTex [[texture(3)]],
        constant float& noiseSigma [[buffer(0)]],
        constant float2& shift [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= refTex.get_width() || gid.y >= refTex.get_height()) return;

        int sx = clamp(int(gid.x) + int(round(shift.x)), 0, int(altTex.get_width()) - 1);
        int sy = clamp(int(gid.y) + int(round(shift.y)), 0, int(altTex.get_height()) - 1);

        float4 refP = refTex.read(gid);
        float4 altP = altTex.read(uint2(sx, sy));

        float diff = length(altP.rgb - refP.rgb);
        float denom = max(noiseSigma, 0.005);
        // Smooth Tukey/Gaussian-like rejection weight to prevent motion ghosting
        float w = exp(-(diff * diff) / (2.0 * denom * denom * 9.0));

        float4 acc = accumTex.read(gid);
        float prevW = weightTex.read(gid).r;
        accumTex.write(acc + altP * w, gid);
        weightTex.write(float4(prevW + w, 0.0, 0.0, 1.0), gid);
    }

    // Divide accumulated HDR+ burst sum by accumulated per-pixel weights
    kernel void hdrPlusNormalize(
        texture2d<float, access::read> accumTex [[texture(0)]],
        texture2d<float, access::read> weightTex [[texture(1)]],
        texture2d<float, access::write> outputTex [[texture(2)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= accumTex.get_width() || gid.y >= accumTex.get_height()) return;
        float4 acc = accumTex.read(gid);
        float w = max(weightTex.read(gid).r, 1.0);
        outputTex.write(float4(clamp(acc.rgb / w, 0.0, 1.0), 1.0), gid);
    }

    // HDRNet Custom Metal BilateralSliceApply kernel
    // Samples a 3D bilateral grid of affine coefficients (3x4 per node) using
    // full-res pixel luminance as the guide map and applies the transform.
    kernel void bilateralSliceApply(
        texture2d<float, access::read> inputTex [[texture(0)]],
        texture3d<float, access::sample> gridA [[texture(1)]],
        texture3d<float, access::sample> gridB [[texture(2)]],
        texture2d<float, access::write> outputTex [[texture(3)]],
        constant float& strength [[buffer(0)]],
        constant float& shadows [[buffer(1)]],
        constant float& highlights [[buffer(2)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = inputTex.get_width();
        uint h = inputTex.get_height();
        if (gid.x >= w || gid.y >= h) return;

        constexpr sampler s3(filter::linear, address::clamp_to_edge);
        float2 uv = (float2(gid) + 0.5) / float2(w, h);
        float3 rgb = inputTex.read(gid).rgb;
        float guide = clamp(luma(rgb), 0.0, 1.0);

        float3 gridCoord = float3(uv.x, uv.y, guide);
        float3 gain = gridA.sample(s3, gridCoord).rgb;
        float3 bias = gridB.sample(s3, gridCoord).rgb;

        float3 enhanced = clamp(rgb * gain + bias, 0.0, 1.0);
        float3 blended = mix(rgb, enhanced, clamp(strength, 0.0, 1.0));
        blended = applyShadowsHighlights(blended, shadows, highlights);
        outputTex.write(float4(blended, 1.0), gid);
    }

    // Unsharp-mask sharpen + subtle luma-preserving denoise post pass
    kernel void sharpenDenoise(
        texture2d<float, access::read> inputTex [[texture(0)]],
        texture2d<float, access::write> outputTex [[texture(1)]],
        constant float& sharpenAmount [[buffer(0)]],
        constant float& denoiseAmount [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint w = inputTex.get_width();
        uint h = inputTex.get_height();
        if (gid.x >= w || gid.y >= h) return;

        float3 c = inputTex.read(gid).rgb;
        float3 sum = float3(0.0);
        float wSum = 0.0;

        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                uint2 p = uint2(clamp(int(gid.x) + dx, 0, int(w) - 1),
                                clamp(int(gid.y) + dy, 0, int(h) - 1));
                float3 n = inputTex.read(p).rgb;
                float d = length(n - c);
                float bilatW = exp(-(d * d) / 0.015);
                sum += n * bilatW;
                wSum += bilatW;
            }
        }
        float3 denoised = sum / max(wSum, 0.0001);
        float3 base = mix(c, denoised, clamp(denoiseAmount, 0.0, 1.0));
        float3 detail = base - denoised;
        float3 outC = clamp(base + detail * (sharpenAmount * 1.6), 0.0, 1.0);
        outputTex.write(float4(outC, 1.0), gid);
    }
    """
}
