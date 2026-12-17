#include <metal_stdlib>
using namespace metal;

// MARK: - Shared Uniforms & Buffer Layouts (Strict 16-byte Aligned Match with Swift)

struct MeshVertexIn {
    float3 position [[attribute(0)]];
    float3 normal   [[attribute(1)]];
    float2 uv       [[attribute(2)]];
};

struct FrameUniforms {
    float4x4 viewProj;
    float4x4 invViewProj;
    float4 cameraPosTime;      // xyz = camera world pos, w = animTimeSec
    float4 cameraRightFov;     // xyz = right, w = tanHalfFovY
    float4 cameraUpAspect;     // xyz = up, w = unused
    float4 cameraForwardSun;   // xyz = forward, w = sunRadius
    float4 viewportInfo;       // x = pxW, y = pxH, z = pixelsScale, w = unused
    float4 projScale;          // x = proj[0][0], y = proj[1][1], z = near, w = far
    float4 atmosphereParams;   // x = beltRadius, y = beltWidth, z = kuiperRadius, w = kuiperWidth
    float4 toneParams;         // x = intensity, y = edrHeadroom, z = bloomStrength, w = exposure
};

struct PlanetUniforms {
    float4x4 modelMatrix;
    float4x4 normalMatrix;
    float4 centerAndRadius;      // xyz = world center, w = visual radius
    float4 tintAndID;            // rgb = fallback tint, w = bodyID (0..8, -1 sun)
    float4 atmosphereAndStrength;// rgb = atmo tint, w = strength
    float4 surfaceParams;        // x = cloudSpinOffsetU, y = terminatorSoft, z = isEarthFlag, w = isSaturnFlag
    float4 saturnCenterAndRadius;// xyz = saturn world pos, w = saturn radius
    float4 saturnRingNormal;     // xyz = saturn ring world unit normal, w = ringInnerRatio
    float4 saturnRingRadii;      // x = innerRatio (1.22), y = outerRatio (2.38), z = shadowSoft, w = unused
};

struct StarInstance {
    float4 dirAndRadius;   // xyz = unit sky direction, w = angular scale
    float4 colorAndPhase;  // rgb = HDR linear radiance, w = twinkle phase
};

struct AsteroidInstance {
    float4 orbitAndY;         // x = orbitR, y = baseAngle, z = yOffset, w = angularSpeed
    float4 scaleAndSpin;      // xyz = local scales, w = spinSpeed
    float4 spinAxisAndPhase;  // xyz = unit spin axis, w = initialPhase
    float4 albedoAndKind;     // rgb = albedo tint, w = 0.0 (Main) or 1.0 (Kuiper)
};

struct SegmentInstance {
    float4 startAndWidth;     // xyz = start world pos, w = width in CSS-like points * scale
    float4 endAndMode;        // xyz = end world pos, w = additiveBoost
    float4 colorAndAlpha;     // rgb = linear color, a = alpha
};

struct VesselInstance {
    float4 posAndSize;        // xyz = world pos, w = core diameter in px
    float4 colorAndPulse;     // rgb = linear color, w = activity pulse (0..1)
};

struct BloomUniforms {
    float4 texelAndParams;    // xy = 1/srcSize, z = threshold, w = knee
};

// MARK: - Math Utilities

inline float pixelsPerUnitAtW(constant FrameUniforms& f, float wClip) {
    return (0.5 * f.viewportInfo.y * abs(f.projScale.y)) / max(wClip, 0.05);
}

inline float3x3 axisAngleMatrix(float3 axis, float angle) {
    float c = cos(angle);
    float s = sin(angle);
    float t = 1.0 - c;
    float3 a = normalize(axis);
    return float3x3(
        float3(t * a.x * a.x + c,       t * a.x * a.y + a.z * s, t * a.x * a.z - a.y * s),
        float3(t * a.x * a.y - a.z * s, t * a.y * a.y + c,       t * a.y * a.z + a.x * s),
        float3(t * a.x * a.z + a.y * s, t * a.y * a.z - a.x * s, t * a.z * a.z + c)
    );
}

inline float2 equirectangularUV(float3 dir) {
    float3 d = normalize(dir);
    float lon = atan2(-d.z, d.x);
    float u = fract(lon / (2.0 * M_PI_F));
    float v = acos(clamp(d.y, -1.0, 1.0)) / M_PI_F;
    return float2(u, v);
}

inline float sampleSaturnRingMask(
    float3 hitPos,
    float3 sunDir,
    constant PlanetUniforms& p,
    texture2d<float> ringTex,
    sampler ringSampler
) {
    float3 satC = p.saturnCenterAndRadius.xyz;
    float satR = p.saturnCenterAndRadius.w;
    float3 rn = normalize(p.saturnRingNormal.xyz);
    float denom = dot(sunDir, rn);
    if (abs(denom) < 0.001) return 1.0;
    float t = dot(satC - hitPos, rn) / denom;
    if (t <= 0.0) return 1.0;
    float3 rHit = hitPos + sunDir * t;
    float rr = length(rHit - satC) / max(satR, 0.0001);
    float rIn = p.saturnRingRadii.x;
    float rOut = p.saturnRingRadii.y;
    if (rr <= rIn || rr >= rOut) return 1.0;
    float u = (rr - rIn) / max(rOut - rIn, 0.001);
    float4 ringSample = ringTex.sample(ringSampler, float2(clamp(u, 0.002, 0.998), 0.5));
    return mix(1.0, 0.14, clamp(ringSample.a * 1.15, 0.0, 0.92));
}

// MARK: - 1. Infinite-Resolution Procedural Milky Way Skybox (Zero Texel Magnification on 4K/6K Side Displays)

inline float hash31(float3 p) {
    p = fract(p * 0.1031);
    p += dot(p, p.yzx + 33.33);
    return fract((p.x + p.y) * p.z);
}

inline float valueNoise3D(float3 p) {
    float3 i = floor(p);
    float3 f = fract(p);
    // C2 quintic interpolation for silky, band-free gradients at any FOV or off-axis display angle
    float3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    float n000 = hash31(i + float3(0.0, 0.0, 0.0));
    float n100 = hash31(i + float3(1.0, 0.0, 0.0));
    float n010 = hash31(i + float3(0.0, 1.0, 0.0));
    float n110 = hash31(i + float3(1.0, 1.0, 0.0));
    float n001 = hash31(i + float3(0.0, 0.0, 1.0));
    float n101 = hash31(i + float3(1.0, 0.0, 1.0));
    float n011 = hash31(i + float3(0.0, 1.0, 1.0));
    float n111 = hash31(i + float3(1.0, 1.0, 1.0));

    float nx00 = mix(n000, n100, u.x);
    float nx10 = mix(n010, n110, u.x);
    float nx01 = mix(n001, n101, u.x);
    float nx11 = mix(n011, n111, u.x);
    float nxy0 = mix(nx00, nx10, u.y);
    float nxy1 = mix(nx01, nx11, u.y);
    return mix(nxy0, nxy1, u.z);
}

inline float fbm3D(float3 p) {
    float sum = 0.0;
    float amp = 0.52;
    float3 q = p;
    for (int k = 0; k < 5; ++k) {
        sum += amp * valueNoise3D(q);
        q = q * 2.04 + float3(13.7, -9.2, 7.4);
        amp *= 0.5;
    }
    return sum;
}

inline float3 cubeFaceDirection(uint face, float2 uv) {
    float u = uv.x * 2.0 - 1.0;
    float v = 1.0 - uv.y * 2.0;
    switch (face) {
        case 0: return normalize(float3( 1.0,    v,   -u)); // +X
        case 1: return normalize(float3(-1.0,    v,    u)); // -X
        case 2: return normalize(float3(   u,  1.0,   -v)); // +Y
        case 3: return normalize(float3(   u, -1.0,    v)); // -Y
        case 4: return normalize(float3(   u,    v,  1.0)); // +Z
        default: return normalize(float3( -u,    v, -1.0)); // -Z
    }
}

/// One-shot startup compute kernel baking the 3D procedural Milky Way into a seamless 512×512×6 HDR cubemap.
/// Eliminates ~120 per-pixel noise hashes across 20M+ multi-display pixels while preserving 100% grainless 16-bit HDR smoothness.
kernel void bakeMilkyWayCube(
    texture2d_array<float, access::write> outFaces [[texture(0)]],
    uint3 gid [[thread_position_in_grid]]
) {
    uint size = outFaces.get_width();
    if (gid.x >= size || gid.y >= size || gid.z >= 6) return;

    float2 uv = (float2(gid.xy) + 0.5) / float(size);
    float3 galDir = cubeFaceDirection(gid.z, uv);

    float lat = abs(galDir.y);
    float bandBroad = exp(-lat * lat * 7.5);
    float bandCore = exp(-lat * lat * 32.0);

    float warp = fbm3D(galDir * 2.4 + float3(2.1, -1.3, 0.7));
    float cloud = fbm3D(galDir * 4.2 + float3(warp * 1.15, -warp * 0.85, warp * 0.65));
    float fineDust = fbm3D(galDir * 9.5 + float3(-warp * 0.7, warp * 0.9, 1.4));

    float riftNoise = smoothstep(0.36, 0.72, fineDust);
    float dustAbsorption = 1.0 - bandCore * riftNoise * 0.72;
    float bulge = pow(max(dot(galDir, normalize(float3(0.82, 0.0, -0.57))), 0.0), 4.0) * bandBroad;

    float3 deepVoid = float3(0.00022, 0.00032, 0.00072);
    float nebulaMask = smoothstep(0.34, 0.82, cloud) * bandBroad * dustAbsorption;
    float coreMask = smoothstep(0.38, 0.84, cloud * 0.65 + fineDust * 0.35) * bandCore * dustAbsorption;

    float3 coolNebula = float3(0.0062, 0.0092, 0.0172) * nebulaMask;
    float3 warmCore = float3(0.0135, 0.0110, 0.0085) * (coreMask * 0.55 + bulge * 0.45 * dustAbsorption);
    outFaces.write(float4(deepVoid + coolNebula + warmCore, 1.0), gid.xy, gid.z);
}

struct FullscreenVSOut {
    float4 clipPos [[position]];
    float2 uv;
};

vertex FullscreenVSOut fullscreenVertex(uint vid [[vertex_id]]) {
    constexpr float2 kPos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    FullscreenVSOut out;
    float2 p = kPos[vid];
    out.clipPos = float4(p, 0.9999, 1.0);
    // Flip Y so uv=(0,0) maps top-left in Metal texture coordinates
    out.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    return out;
}

fragment float4 skyboxFragment(
    FullscreenVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    texturecube<float> milkyWayCube [[texture(0)]],
    sampler clampSampler [[sampler(1)]]
) {
    float2 ndc = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
    float4 worldFar = frame.invViewProj * float4(ndc, 1.0, 1.0);
    float3 worldDir = normalize(worldFar.xyz / worldFar.w - frame.cameraPosTime.xyz);

    // Tilt Milky Way plane ~60.2° relative to ecliptic + very slow cosmic drift
    float drift = frame.cameraPosTime.w * 0.0004;
    float3x3 galTilt = axisAngleMatrix(normalize(float3(0.72, 0.18, -0.67)), 1.051);
    float3x3 galSpin = axisAngleMatrix(float3(0.0, 1.0, 0.0), drift);
    float3 galDir = galTilt * (galSpin * worldDir);

    return milkyWayCube.sample(clampSampler, galDir);
}

// MARK: - 2. Celestial Starfield (9,000 Crisp Airy-Disc HDR Stars, Anchored at Infinity)

struct StarVSOut {
    float4 clipPos [[position]];
    float2 localCoord;
    float3 hdrColor;
    float starGlint;
};

vertex StarVSOut starVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant StarInstance* stars [[buffer(3)]]
) {
    constexpr float2 kQuad[6] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0), float2( 1.0,  1.0),
        float2(-1.0, -1.0), float2( 1.0,  1.0), float2(-1.0,  1.0)
    };
    StarInstance s = stars[iid];
    // Anchor strictly at optical infinity relative to the camera so wide multi-display frustums never distort parallax
    float3 worldPos = frame.cameraPosTime.xyz + s.dirAndRadius.xyz * 28.0;
    float4 centerClip = frame.viewProj * float4(worldPos, 1.0);

    float2 quad = kQuad[vid];
    StarVSOut out;
    if (centerClip.w <= 0.1) {
        out.clipPos = float4(-10.0, -10.0, 2.0, 1.0);
        out.localCoord = quad;
        out.hdrColor = float3(0.0);
        out.starGlint = 0.0;
        return out;
    }

    // Crisp pinpoint minimum radius (0.82 pt * pxScale) prevents sub-pixel flicker without bloated fuzzy discs
    float pxScale = frame.viewportInfo.z;
    float rawDesired = s.dirAndRadius.w * pxScale;
    float desiredPx = max(0.82 * pxScale, rawDesired);
    float ndcScaleX = (desiredPx * 2.0) / max(frame.viewportInfo.x, 1.0);
    float ndcScaleY = (desiredPx * 2.0) / max(frame.viewportInfo.y, 1.0);

    out.clipPos = centerClip;
    out.clipPos.xy += quad * float2(ndcScaleX, ndcScaleY) * centerClip.w;
    // Clamp behind foreground planets cleanly while inside far plane (z < 1.0)
    out.clipPos.z = centerClip.w * 0.9985;
    out.localCoord = quad;

    float tw = 0.90 + 0.10 * sin(frame.cameraPosTime.w * 0.28 + s.colorAndPhase.w);
    // Conserve sub-pixel flux so faint distant stars stay silky instead of flashing
    float fluxConservation = min(1.0, (rawDesired * rawDesired) / max(desiredPx * desiredPx, 0.001));
    out.hdrColor = s.colorAndPhase.rgb * tw * mix(0.26, 1.0, fluxConservation);
    out.starGlint = smoothstep(1.32, 2.00, s.dirAndRadius.w);
    return out;
}

fragment float4 starFragment(StarVSOut in [[stage_in]]) {
    float2 p = in.localCoord;
    float r = length(p);
    if (r > 1.0) discard_fragment();

    // Photographic Airy-disc PSF: razor-fine pinpoint core + tight silk halo
    float core = exp(-r * r * 18.0);
    float halo = exp(-r * 5.4) * 0.15;
    // Ultra-delicate 4-point diffraction cross strictly on rarest bright navigational stars
    float spikeH = exp(-abs(p.y) * 24.0) * exp(-abs(p.x) * 3.6);
    float spikeV = exp(-abs(p.x) * 24.0) * exp(-abs(p.y) * 3.6);
    float spikes = (spikeH + spikeV) * 0.22 * in.starGlint;
    float edge = 1.0 - smoothstep(0.60, 1.0, r);
    float profile = edge * (core + halo + spikes);
    return float4(in.hdrColor * profile, 1.0);
}

// MARK: - 3. Continuous Translucent Ecliptic Dust Belts (Zero Aliasing)

struct DustVSOut {
    float4 clipPos [[position]];
    float2 xzPos;
    float3 baseTint;
    float beltRadius;
    float beltWidth;
    float baseAlpha;
};

vertex DustVSOut dustBeltVertex(
    MeshVertexIn v [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant PlanetUniforms& p [[buffer(2)]]
) {
    // Re-use PlanetUniforms fields for belt geometry:
    // centerAndRadius.x = beltRadius, y = beltWidth, z = baseAlpha
    float4 worldPos = float4(v.position, 1.0);
    DustVSOut out;
    out.clipPos = frame.viewProj * worldPos;
    out.xzPos = v.position.xz;
    out.baseTint = p.tintAndID.rgb;
    out.beltRadius = p.centerAndRadius.x;
    out.beltWidth = p.centerAndRadius.y;
    out.baseAlpha = p.centerAndRadius.z;
    return out;
}

fragment float4 dustBeltFragment(
    DustVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]]
) {
    float r = length(in.xzPos);
    float ang = atan2(-in.xzPos.y, in.xzPos.x) + frame.cameraPosTime.w * 0.0025;
    float beltDelta = (r - in.beltRadius) / max(in.beltWidth, 0.001);
    float env = exp(-(beltDelta * beltDelta));
    float organic = 0.68
        + 0.20 * sin(ang * 5.0 + r * 9.0) * cos(ang * 3.0 - r * 6.0)
        + 0.12 * cos(ang * 8.0 - r * 14.0);
    float camDist = length(frame.cameraPosTime.xyz - float3(in.xzPos.x, 0.0, in.xzPos.y));
    float nearFade = smoothstep(0.95, 2.40, camDist);
    float lum = env * organic * in.baseAlpha * nearFade;
    return float4(in.baseTint * lum, lum);
}

// MARK: - 4. Instanced 3D Faceted Asteroids (Single-Draw, Nyquist & Off-Axis Clamped)

struct AsteroidVSOut {
    float4 clipPos [[position]];
    float3 worldNormal;
    float3 worldPos;
    float3 albedo;
    float visibility;
};

vertex AsteroidVSOut asteroidVertex(
    MeshVertexIn v [[stage_in]],
    uint iid [[instance_id]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant AsteroidInstance* instances [[buffer(3)]]
) {
    AsteroidInstance inst = instances[iid];
    float orbitR = inst.orbitAndY.x;
    float angle = inst.orbitAndY.y + frame.cameraPosTime.w * inst.orbitAndY.w;
    float3 center = float3(cos(angle) * orbitR, inst.orbitAndY.z, -sin(angle) * orbitR);

    float4 centerClip = frame.viewProj * float4(center, 1.0);
    AsteroidVSOut out;
    float nearFade = smoothstep(0.95, 2.35, centerClip.w);
    if (centerClip.w <= 0.1 || nearFade < 0.01) {
        out.clipPos = float4(-10.0, -10.0, 2.0, 1.0);
        out.worldNormal = float3(0, 1, 0);
        out.worldPos = center;
        out.albedo = float3(0);
        out.visibility = 0.0;
        return out;
    }

    float pxPerUnit = pixelsPerUnitAtW(frame, centerClip.w);
    float maxLocalR = max(inst.scaleAndSpin.x, max(inst.scaleAndSpin.y, inst.scaleAndSpin.z));
    float pxDiam = maxLocalR * 2.0 * pxPerUnit;

    // Compensate wide off-center multi-display perspective stretch & cap max rock diameter
    // so near/peripheral Kuiper rocks stay pebble-fine rather than coarse stretched polygons.
    float3 rayDir = normalize(center - frame.cameraPosTime.xyz);
    float cosOff = clamp(dot(rayDir, frame.cameraForwardSun.xyz), 0.35, 1.0);
    float maxAllowedPx = 4.2 * frame.viewportInfo.z;
    float upperCapScale = (pxDiam > maxAllowedPx) ? (maxAllowedPx / max(pxDiam, 0.001)) : 1.0;

    // Anti-flicker Nyquist clamp: melt microscopic sub-pixel gravel cleanly into black
    float clampScale = (pxDiam < 1.15) ? clamp(1.15 / max(pxDiam, 0.05), 1.0, 1.5) : 1.0;
    float finalScale = clampScale * upperCapScale * mix(0.58, 1.0, cosOff);
    float subpixelFade = (smoothstep(0.26, 1.15, pxDiam) / (clampScale * clampScale)) * nearFade * mix(0.65, 1.0, cosOff);
    if (subpixelFade < 0.015) {
        out.clipPos = float4(-10.0, -10.0, 2.0, 1.0);
        out.worldNormal = float3(0, 1, 0);
        out.worldPos = center;
        out.albedo = float3(0);
        out.visibility = 0.0;
        return out;
    }

    float3x3 tumble = axisAngleMatrix(inst.spinAxisAndPhase.xyz, inst.spinAxisAndPhase.w + frame.cameraPosTime.w * inst.scaleAndSpin.w);
    float3 localScaled = v.position * (inst.scaleAndSpin.xyz * finalScale);
    float3 worldOffset = tumble * localScaled;
    float3 worldPos = center + worldOffset;

    out.clipPos = frame.viewProj * float4(worldPos, 1.0);
    out.worldNormal = normalize(tumble * v.normal);
    out.worldPos = worldPos;
    out.albedo = inst.albedoAndKind.rgb;
    out.visibility = subpixelFade;
    return out;
}

fragment float4 asteroidFragment(
    AsteroidVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]]
) {
    if (in.visibility < 0.01) discard_fragment();
    float3 N = normalize(in.worldNormal);
    float3 L = normalize(-in.worldPos);
    float3 V = normalize(frame.cameraPosTime.xyz - in.worldPos);

    float ndl = max(dot(N, L), 0.0);
    float rim = pow(1.0 - max(dot(N, V), 0.0), 2.8) * 0.10 * smoothstep(-0.2, 0.5, dot(N, L));
    float3 col = in.albedo * (0.008 + ndl * 0.46 + rim) * in.visibility;
    return float4(col, 1.0);
}

// MARK: - 5. Solar Photosphere & Corona

/// Cancels rectilinear wide-FOV "egg planet" stretching on off-center multi-display monitors.
/// Compresses local offsets strictly along the radial tangent perpendicular to the view ray by cos(theta),
/// yielding a 1.000:1 perfect circular silhouette on every display while preserving exact world-space lighting & seams.
inline float3 destretchOffAxisOffset(float3 offset, float3 bodyCenter, constant FrameUniforms& frame) {
    float3 toBody = bodyCenter - frame.cameraPosTime.xyz;
    float dist = length(toBody);
    if (dist < 1e-4) return offset;
    float3 v = toBody / dist;
    float3 F = frame.cameraForwardSun.xyz;
    float cosT = clamp(dot(v, F), 0.25, 1.0);
    float3 rad = F - v * cosT;
    float radLen = length(rad);
    if (radLen < 1e-4) return offset;
    float3 T = rad / radLen;
    return offset + T * (dot(offset, T) * (cosT - 1.0));
}

struct PlanetVSOut {
    float4 clipPos [[position]];
    float3 worldPos;
    float3 worldNormal;
    float3 worldTangent;
    float3 worldBitangent;
    float2 uv;
};

vertex PlanetVSOut celestialVertex(
    MeshVertexIn v [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant PlanetUniforms& p [[buffer(2)]]
) {
    float4 worldPos4 = p.modelMatrix * float4(v.position, 1.0);
    float3 N = normalize((p.normalMatrix * float4(v.normal, 0.0)).xyz);

    float3 rawT = float3(v.normal.z, 0.0, -v.normal.x);
    float3 objT = length(rawT) > 1e-4 ? normalize(rawT) : float3(1.0, 0.0, 0.0);
    float3 T = normalize((p.normalMatrix * float4(objT, 0.0)).xyz);
    // Re-orthogonalize T against N cleanly with pole singularity NaN guard
    float3 orthoT = T - N * dot(N, T);
    T = length(orthoT) > 1e-4 ? normalize(orthoT) : normalize(cross(N, abs(N.y) < 0.99 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0)));
    float3 B = cross(N, T);

    float3 bodyCenter = p.centerAndRadius.xyz;
    float3 drawWorldPos = bodyCenter + destretchOffAxisOffset(worldPos4.xyz - bodyCenter, bodyCenter, frame);

    PlanetVSOut out;
    out.clipPos = frame.viewProj * float4(drawWorldPos, 1.0);
    out.worldPos = worldPos4.xyz;
    out.worldNormal = N;
    out.worldTangent = T;
    out.worldBitangent = B;
    out.uv = v.uv;
    return out;
}

fragment float4 sunFragment(
    PlanetVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    texture2d<float> sunTex [[texture(0)]],
    sampler wrapSampler [[sampler(0)]]
) {
    float3 N = normalize(in.worldNormal);
    float3 V = normalize(frame.cameraPosTime.xyz - in.worldPos);
    float t = frame.cameraPosTime.w;

    float2 uvA = float2(in.uv.x + t * 0.0042, in.uv.y);
    float2 uvB = float2(in.uv.x - t * 0.0026, clamp(in.uv.y + sin(in.uv.x * 12.56 + t * 0.08) * 0.008, 0.002, 0.998));

    float3 sA = sunTex.sample(wrapSampler, uvA).rgb;
    float3 sB = sunTex.sample(wrapSampler, uvB).rgb;
    float3 gran = mix(sA, sB, 0.45);

    // Eddington limb darkening + blazing molten active spots -> feeds HDR Bloom
    float ndv = clamp(dot(N, V), 0.0, 1.0);
    float limbDark = mix(0.38, 1.0, pow(ndv, 0.52));
    float flareEdge = pow(1.0 - ndv, 3.6);

    float3 warmBase = gran * float3(1.22, 0.94, 0.72);
    float activeBoost = smoothstep(0.45, 0.92, dot(gran, float3(0.333)));
    float intensityScale = mix(0.86, 1.08, frame.toneParams.x);
    float3 hdr = warmBase * (1.85 + activeBoost * 1.95) * limbDark * intensityScale;
    hdr += float3(1.45, 0.48, 0.09) * flareEdge * (0.65 + 0.35 * frame.toneParams.x);
    return float4(hdr, 1.0);
}

struct CoronaVSOut {
    float4 clipPos [[position]];
    float2 quad;
};

vertex CoronaVSOut coronaVertex(
    uint vid [[vertex_id]],
    constant FrameUniforms& frame [[buffer(1)]]
) {
    constexpr float2 kQuad[6] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0), float2( 1.0,  1.0),
        float2(-1.0, -1.0), float2( 1.0,  1.0), float2(-1.0,  1.0)
    };
    float2 q = kQuad[vid];
    float coronaWorldR = frame.cameraForwardSun.w * 6.2;
    float3 worldPos = frame.cameraRightFov.xyz * (q.x * coronaWorldR)
                    + frame.cameraUpAspect.xyz * (q.y * coronaWorldR);
    CoronaVSOut out;
    out.clipPos = frame.viewProj * float4(worldPos, 1.0);
    out.quad = q;
    return out;
}

fragment float4 coronaFragment(
    CoronaVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]]
) {
    float r = length(in.quad) * 6.2; // In units of sunRadius
    if (r > 6.2) discard_fragment();

    float t = frame.cameraPosTime.w;
    float intensity = frame.toneParams.x;
    float breathe = 1.0 + 0.025 * sin(t * 0.35) * intensity;

    float inner = exp(-max(0.0, r - 0.85) * 4.2 / breathe) * (0.72 + 0.24 * intensity);
    float mid   = exp(-r * 1.45 / breathe) * (0.28 + 0.14 * intensity);
    float outer = exp(-r * 0.62) * 0.065;

    float ang = atan2(in.quad.y, in.quad.x);
    float streamers = 0.82
        + 0.18 * sin(ang * 7.0 + t * 0.03) * cos(ang * 4.0 - t * 0.02)
        + 0.08 * sin(ang * 13.0 - t * 0.045);

    float fadeOuter = 1.0 - smoothstep(4.2, 6.2, r);
    float3 col = float3(1.00, 0.86, 0.56) * inner
               + float3(0.98, 0.54, 0.18) * mid * streamers
               + float3(0.84, 0.32, 0.08) * outer * streamers;
    return float4(col * fadeOuter * 0.52, 1.0);
}

// MARK: - 6. PBR Planetary Surfaces (NASA Imagery + Normals + Cloud Shadows + Ring Shadows)

fragment float4 planetFragment(
    PlanetVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant PlanetUniforms& p [[buffer(2)]],
    texture2d<float> albedoTex [[texture(0)]],
    texture2d<float> normalTex [[texture(1)]],
    texture2d<float> specularTex [[texture(2)]],
    texture2d<float> cloudsTex [[texture(3)]],
    texture2d<float> saturnRingTex [[texture(4)]],
    sampler wrapSampler [[sampler(0)]],
    sampler clampSampler [[sampler(1)]]
) {
    float3 geoN = normalize(in.worldNormal);
    float3 L = normalize(-in.worldPos);
    float3 V = normalize(frame.cameraPosTime.xyz - in.worldPos);

    float3 albedo = albedoTex.sample(wrapSampler, in.uv).rgb;
    float3 N = geoN;

    bool isEarth = p.surfaceParams.z > 0.5;
    bool isSaturn = p.surfaceParams.w > 0.5;
    float bodyID = p.tintAndID.w;

    float specMask = 0.0;
    float cloudShadow = 1.0;

    if (isEarth) {
        // Tangent-space normal map perturbation
        float3 mapN = normalTex.sample(wrapSampler, in.uv).xyz * 2.0 - 1.0;
        mapN.xy *= 0.85;
        N = normalize(in.worldTangent * mapN.x + in.worldBitangent * mapN.y + geoN * mapN.z);
        specMask = specularTex.sample(wrapSampler, in.uv).r;

        // Soft cloud layer shadow projected slightly opposite to solar vector in UV space
        float2 cloudUV = float2(in.uv.x + p.surfaceParams.x + 0.0022, in.uv.y);
        float cDensity = cloudsTex.sample(wrapSampler, cloudUV).r;
        cloudShadow = 1.0 - smoothstep(0.28, 0.92, cDensity) * 0.42;
    } else if (bodyID < 0.5 || abs(bodyID - 3.0) < 0.5 || abs(bodyID - 8.0) < 0.5) {
        // Subtle crater/topography micro-relief from albedo gradients for Mercury, Mars, Moon
        float texelU = 1.0 / 2048.0;
        float hL = dot(albedoTex.sample(wrapSampler, float2(in.uv.x - texelU, in.uv.y)).rgb, float3(0.333));
        float hR = dot(albedoTex.sample(wrapSampler, float2(in.uv.x + texelU, in.uv.y)).rgb, float3(0.333));
        float hU = dot(albedoTex.sample(wrapSampler, float2(in.uv.x, max(0.001, in.uv.y - texelU))).rgb, float3(0.333));
        float hD = dot(albedoTex.sample(wrapSampler, float2(in.uv.x, min(0.999, in.uv.y + texelU))).rgb, float3(0.333));
        float3 bump = normalize(float3((hL - hR) * 1.4, (hU - hD) * 1.4, 1.0));
        N = normalize(in.worldTangent * bump.x + in.worldBitangent * bump.y + geoN * bump.z);
    }

    float termSoft = max(p.surfaceParams.y, 0.02);
    float rawNdl = dot(N, L);
    float geoNdl = dot(geoN, L);
    float diff = smoothstep(-termSoft, 0.85, rawNdl) * smoothstep(-termSoft * 1.2, 0.14, geoNdl);

    float ringShadow = 1.0;
    if (isSaturn) {
        ringShadow = sampleSaturnRingMask(in.worldPos, L, p, saturnRingTex, clampSampler);
    }

    // Specular ocean sun glint on Earth
    float3 specCol = float3(0.0);
    if (specMask > 0.05 && geoNdl > 0.0) {
        float3 H = normalize(L + V);
        float ndh = max(dot(N, H), 0.0);
        float glint = pow(ndh, 52.0) * 0.42 * specMask * smoothstep(0.0, 0.25, geoNdl);
        specCol = float3(1.0, 0.94, 0.84) * glint * cloudShadow;
    }

    // Velvety dark night side (zero twinkling fake city lights) + soft terminator atmospheric glow
    float twArg = (geoNdl + 0.03) / 0.14;
    float3 twilight = p.atmosphereAndStrength.rgb * p.atmosphereAndStrength.w
                    * exp(-(twArg * twArg)) * 0.14;
    float ndv = clamp(dot(geoN, V), 0.0, 1.0);
    float fresnel = pow(1.0 - ndv, 3.6);
    float sunFacing = smoothstep(-0.18, 0.45, geoNdl);
    float3 limbScat = p.atmosphereAndStrength.rgb * fresnel * sunFacing * p.atmosphereAndStrength.w * 0.42;

    float3 lit = albedo * (0.015 + diff * cloudShadow * ringShadow * 1.08)
               + specCol
               + twilight
               + limbScat;
    return float4(lit, 1.0);
}

// MARK: - 7. 3D Floating Earth Cloud Sphere

fragment float4 cloudFragment(
    PlanetVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant PlanetUniforms& p [[buffer(2)]],
    texture2d<float> cloudsTex [[texture(0)]],
    sampler wrapSampler [[sampler(0)]]
) {
    float3 N = normalize(in.worldNormal);
    float3 L = normalize(-in.worldPos);
    float2 uv = float2(in.uv.x + p.surfaceParams.x, in.uv.y);
    float c = cloudsTex.sample(wrapSampler, uv).r;

    float alpha = smoothstep(0.18, 0.92, c) * 0.78;
    if (alpha < 0.01) discard_fragment();

    float ndl = dot(N, L);
    float dayLight = smoothstep(-0.12, 0.52, ndl);
    float tArg = (ndl + 0.02) / 0.14;
    float terminator = exp(-(tArg * tArg));
    float3 cloudTint = mix(float3(0.95, 0.97, 1.0), float3(1.0, 0.72, 0.50), terminator * 0.48);
    float3 col = cloudTint * (0.014 + dayLight * 1.05);
    return float4(col, alpha);
}

// MARK: - 8. Analytical Rayleigh / Mie Atmospheric Limb Shell

fragment float4 atmosphereFragment(
    PlanetVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant PlanetUniforms& p [[buffer(2)]]
) {
    float strength = p.atmosphereAndStrength.w;
    if (strength <= 0.005) discard_fragment();

    float3 ro = frame.cameraPosTime.xyz;
    float3 rd = normalize(in.worldPos - ro);
    float3 center = p.centerAndRadius.xyz;
    float R = p.centerAndRadius.w;

    float3 oc = ro - center;
    float b = dot(oc, rd);
    float perpSq = max(0.0, dot(oc, oc) - b * b);
    float perp = sqrt(perpSq) / max(R, 0.0001);

    float rShell = 1.115;
    if (perp > rShell) discard_fragment();

    // Approximate closest-point normal on limb shell for directional solar scatter
    float3 closestPt = ro - b * rd;
    float3 limbN = normalize(closestPt - center);
    float3 L = normalize(-center);
    float sunDot = dot(limbN, L);

    float horizon = smoothstep(-0.26, 0.42, sunDot);
    float twArg = (sunDot + 0.04) / 0.18;
    float twilight = exp(-(twArg * twArg));

    float halo = 0.0;
    if (perp >= 1.0) {
        // Outer limb exponential atmospheric crescent above planet edge
        float h = (perp - 1.0) / (rShell - 1.0);
        halo = exp(-h * 4.4) * (1.0 - smoothstep(0.65, 1.0, h)) * 0.92;
    } else {
        // Subtle grazing airglow over visible upper planet edge
        float edgeProx = 1.0 - sqrt(max(0.0, 1.0 - perp * perp));
        halo = pow(edgeProx, 3.2) * 0.28;
    }

    // Forward Mie scatter around solar direction
    float mie = pow(max(dot(rd, -L), 0.0), 6.0) * 0.32 * smoothstep(-0.2, 0.3, sunDot);
    float3 rayleighCol = p.atmosphereAndStrength.rgb;
    float3 sunsetCol = mix(rayleighCol, float3(1.0, 0.56, 0.26), twilight * 0.35);

    float3 scatter = sunsetCol * halo * horizon * strength * (0.78 + mie);
    return float4(scatter, 1.0);
}

// MARK: - 9. 3D Saturn Rings with Planet Shadow Casting

fragment float4 saturnRingFragment(
    PlanetVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant PlanetUniforms& p [[buffer(2)]],
    texture2d<float> ringTex [[texture(0)]],
    sampler clampSampler [[sampler(1)]]
) {
    float3 satC = p.saturnCenterAndRadius.xyz;
    float satR = p.saturnCenterAndRadius.w;
    float rr = length(in.worldPos - satC) / max(satR, 0.0001);
    float rIn = p.saturnRingRadii.x;
    float rOut = p.saturnRingRadii.y;
    float u = (rr - rIn) / max(rOut - rIn, 0.001);
    if (u <= 0.002 || u >= 0.998) discard_fragment();

    float4 tex = ringTex.sample(clampSampler, float2(u, 0.5));
    float alpha = clamp(tex.a, 0.0, 0.92);
    if (alpha < 0.01) discard_fragment();

    // saturn_ring_alpha.png is non-premultiplied RGBA; lift linear dark bands cleanly for solar reflection
    float3 albedo = mix(float3(0.76, 0.68, 0.56), tex.rgb * 2.15 * float3(1.06, 0.98, 0.86), 0.78);

    // Exact ray-sphere shadow cast by Saturn globe onto rings
    float3 toSun = normalize(-in.worldPos);
    float3 oc = in.worldPos - satC;
    float b = dot(oc, toSun);
    float shadowFactor = 1.0;
    if (b < 0.0) {
        float perp = sqrt(max(0.0, dot(oc, oc) - b * b)) / max(satR, 0.0001);
        shadowFactor = smoothstep(0.96, 1.04, perp);
        shadowFactor = mix(0.08, 1.0, shadowFactor);
    }

    float3 V = normalize(frame.cameraPosTime.xyz - in.worldPos);
    float phaseScatter = 0.92 + 0.18 * pow(max(dot(V, -toSun), 0.0), 3.0);

    return float4(albedo * shadowFactor * phaseScatter, alpha);
}

// MARK: - 10. 3D Screen-Space Segments (Orbits, Wakes & Vessel Trails)

struct SegmentVSOut {
    float4 clipPos [[position]];
    float2 edgeDist; // x = signed lateral coord in [-1, 1], y = signed length coord
    float pxHalfWidth;
    float4 colorAndAlpha;
    float additiveBoost;
};

vertex SegmentVSOut segmentVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant SegmentInstance* segments [[buffer(3)]]
) {
    constexpr float2 kCorner[6] = {
        float2(0.0, -1.0), float2(1.0, -1.0), float2(1.0,  1.0),
        float2(0.0, -1.0), float2(1.0,  1.0), float2(0.0,  1.0)
    };
    SegmentInstance seg = segments[iid];
    float2 c = kCorner[vid];

    float4 clip0 = frame.viewProj * float4(seg.startAndWidth.xyz, 1.0);
    float4 clip1 = frame.viewProj * float4(seg.endAndMode.xyz, 1.0);

    SegmentVSOut out;
    if (clip0.w <= 0.08 || clip1.w <= 0.08) {
        out.clipPos = float4(-10.0, -10.0, 2.0, 1.0);
        out.edgeDist = float2(0.0);
        out.pxHalfWidth = 1.0;
        out.colorAndAlpha = float4(0.0);
        out.additiveBoost = 0.0;
        return out;
    }

    float2 ndc0 = clip0.xy / clip0.w;
    float2 ndc1 = clip1.xy / clip1.w;
    float2 vpSize = max(frame.viewportInfo.xy, float2(1.0));
    float2 px0 = ndc0 * 0.5 * vpSize;
    float2 px1 = ndc1 * 0.5 * vpSize;
    float2 delta = px1 - px0;
    float segLen = length(delta);
    float2 dir = segLen > 0.001 ? delta / segLen : float2(1.0, 0.0);
    float2 perp = float2(-dir.y, dir.x);

    float pxScale = frame.viewportInfo.z;
    float lineW = max(1.05, seg.startAndWidth.w) * pxScale;
    float aaPad = 1.35;
    float halfW = lineW * 0.5 + aaPad;

    float4 baseClip = mix(clip0, clip1, c.x);
    float2 pxOffset = perp * (c.y * halfW);
    float2 ndcOffset = (pxOffset * 2.0) / vpSize;

    out.clipPos = baseClip;
    out.clipPos.xy += ndcOffset * baseClip.w;
    // Clean camera-toward depth bias prevents trajectory/orbit Z-fighting with spinning asteroids & planetary limbs
    out.clipPos.z = max(0.0, out.clipPos.z - 0.00085 * baseClip.w);
    out.edgeDist = float2(c.y * halfW, 0.0);
    out.pxHalfWidth = lineW * 0.5;
    out.colorAndAlpha = seg.colorAndAlpha;
    out.additiveBoost = seg.endAndMode.w;
    return out;
}

fragment float4 segmentFragment(SegmentVSOut in [[stage_in]]) {
    float dist = abs(in.edgeDist.x);
    float aa = 1.0 - smoothstep(max(0.0, in.pxHalfWidth - 0.45), in.pxHalfWidth + 0.85, dist);
    float alpha = in.colorAndAlpha.a * aa;
    if (alpha < 0.004) discard_fragment();
    float3 rgb = in.colorAndAlpha.rgb * (1.0 + in.additiveBoost);
    return float4(rgb * alpha, alpha);
}

// MARK: - 11. Luminous Agent Spacecraft Sprites

struct VesselVSOut {
    float4 clipPos [[position]];
    float2 quad;
    float3 hdrColor;
    float pulse;
};

vertex VesselVSOut vesselVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    constant FrameUniforms& frame [[buffer(1)]],
    constant VesselInstance* vessels [[buffer(3)]]
) {
    constexpr float2 kQuad[6] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0), float2( 1.0,  1.0),
        float2(-1.0, -1.0), float2( 1.0,  1.0), float2(-1.0,  1.0)
    };
    VesselInstance v = vessels[iid];
    float2 q = kQuad[vid];
    float4 centerClip = frame.viewProj * float4(v.posAndSize.xyz, 1.0);

    VesselVSOut out;
    if (centerClip.w <= 0.08) {
        out.clipPos = float4(-10.0, -10.0, 2.0, 1.0);
        out.quad = q;
        out.hdrColor = float3(0.0);
        out.pulse = 0.0;
        return out;
    }

    float pxSize = v.posAndSize.w * frame.viewportInfo.z;
    float ndcX = (pxSize * 2.0) / max(frame.viewportInfo.x, 1.0);
    float ndcY = (pxSize * 2.0) / max(frame.viewportInfo.y, 1.0);

    out.clipPos = centerClip;
    out.clipPos.xy += q * float2(ndcX, ndcY) * centerClip.w;
    // Slight camera-toward depth bias so beacons never Z-fight with asteroid gravel or Earth horizon
    out.clipPos.z = max(0.0, out.clipPos.z - 0.0012 * centerClip.w);
    out.quad = q;
    out.hdrColor = v.colorAndPulse.rgb;
    out.pulse = v.colorAndPulse.w;
    return out;
}

fragment float4 vesselFragment(VesselVSOut in [[stage_in]]) {
    float r = length(in.quad);
    if (r > 1.0) discard_fragment();

    // Sleek crisp beacon + HDR core + soft directional halo
    float core = 1.0 - smoothstep(0.14, 0.30, r);
    float halo = exp(-r * 3.6) * (0.35 + 0.30 * in.pulse);
    float ringArg = (r - 0.62) / 0.10;
    float ring = exp(-(ringArg * ringArg)) * 0.24 * in.pulse;
    float3 whiteHot = mix(in.hdrColor, float3(1.0), 0.55) * (1.2 + 0.8 * in.pulse);
    float3 col = whiteHot * core + in.hdrColor * (halo + ring);
    float alpha = clamp(core + halo + ring, 0.0, 1.0);
    return float4(col, alpha);
}

// MARK: - 12. 5-Level Jimenez HDR Optical Bloom & Final ACES/EDR Composite

fragment float4 bloomPrefilterFragment(
    FullscreenVSOut in [[stage_in]],
    constant BloomUniforms& u [[buffer(1)]],
    texture2d<float> srcTex [[texture(0)]],
    sampler clampSampler [[sampler(1)]]
) {
    float2 texel = u.texelAndParams.xy;
    float3 a = srcTex.sample(clampSampler, in.uv + float2(-texel.x, -texel.y)).rgb;
    float3 b = srcTex.sample(clampSampler, in.uv + float2( texel.x, -texel.y)).rgb;
    float3 c = srcTex.sample(clampSampler, in.uv + float2(-texel.x,  texel.y)).rgb;
    float3 d = srcTex.sample(clampSampler, in.uv + float2( texel.x,  texel.y)).rgb;

    // Karis average to suppress single-pixel fireflies cleanly
    float wA = 1.0 / (1.0 + max(a.r, max(a.g, a.b)));
    float wB = 1.0 / (1.0 + max(b.r, max(b.g, b.b)));
    float wC = 1.0 / (1.0 + max(c.r, max(c.g, c.b)));
    float wD = 1.0 / (1.0 + max(d.r, max(d.g, d.b)));
    float3 col = (a * wA + b * wB + c * wC + d * wD) / max(wA + wB + wC + wD, 1e-4);

    float brightness = max(col.r, max(col.g, col.b));
    float threshold = u.texelAndParams.z;
    float knee = u.texelAndParams.w;
    float rq = clamp(brightness - threshold + knee, 0.0, 2.0 * knee);
    rq = (rq * rq) / max(4.0 * knee, 1e-5);
    float contrib = max(rq, brightness - threshold) / max(brightness, 1e-4);
    return float4(col * contrib, 1.0);
}

fragment float4 bloomDownsampleFragment(
    FullscreenVSOut in [[stage_in]],
    constant BloomUniforms& u [[buffer(1)]],
    texture2d<float> srcTex [[texture(0)]],
    sampler clampSampler [[sampler(1)]]
) {
    float2 t = u.texelAndParams.xy;
    float2 uv = in.uv;
    // Jimenez 13-tap energy-preserving downsample
    float3 A = srcTex.sample(clampSampler, uv + float2(-2.0, -2.0) * t).rgb;
    float3 B = srcTex.sample(clampSampler, uv + float2( 0.0, -2.0) * t).rgb;
    float3 C = srcTex.sample(clampSampler, uv + float2( 2.0, -2.0) * t).rgb;
    float3 D = srcTex.sample(clampSampler, uv + float2(-1.0, -1.0) * t).rgb;
    float3 E = srcTex.sample(clampSampler, uv + float2( 1.0, -1.0) * t).rgb;
    float3 F = srcTex.sample(clampSampler, uv + float2(-2.0,  0.0) * t).rgb;
    float3 G = srcTex.sample(clampSampler, uv).rgb;
    float3 H = srcTex.sample(clampSampler, uv + float2( 2.0,  0.0) * t).rgb;
    float3 I = srcTex.sample(clampSampler, uv + float2(-1.0,  1.0) * t).rgb;
    float3 J = srcTex.sample(clampSampler, uv + float2( 1.0,  1.0) * t).rgb;
    float3 K = srcTex.sample(clampSampler, uv + float2(-2.0,  2.0) * t).rgb;
    float3 L = srcTex.sample(clampSampler, uv + float2( 0.0,  2.0) * t).rgb;
    float3 M = srcTex.sample(clampSampler, uv + float2( 2.0,  2.0) * t).rgb;

    float3 sum = (D + E + I + J) * (0.5 * 0.25);
    sum += (A + B + G + F) * (0.125 * 0.25);
    sum += (B + C + H + G) * (0.125 * 0.25);
    sum += (F + G + L + K) * (0.125 * 0.25);
    sum += (G + H + M + L) * (0.125 * 0.25);
    return float4(sum, 1.0);
}

fragment float4 bloomUpsampleFragment(
    FullscreenVSOut in [[stage_in]],
    constant BloomUniforms& u [[buffer(1)]],
    texture2d<float> srcTex [[texture(0)]],
    sampler clampSampler [[sampler(1)]]
) {
    float2 t = u.texelAndParams.xy;
    float2 uv = in.uv;
    float3 a = srcTex.sample(clampSampler, uv + float2(-t.x, -t.y)).rgb;
    float3 b = srcTex.sample(clampSampler, uv + float2( 0.0, -t.y)).rgb;
    float3 c = srcTex.sample(clampSampler, uv + float2( t.x, -t.y)).rgb;
    float3 d = srcTex.sample(clampSampler, uv + float2(-t.x,  0.0)).rgb;
    float3 e = srcTex.sample(clampSampler, uv).rgb;
    float3 f = srcTex.sample(clampSampler, uv + float2( t.x,  0.0)).rgb;
    float3 g = srcTex.sample(clampSampler, uv + float2(-t.x,  t.y)).rgb;
    float3 h = srcTex.sample(clampSampler, uv + float2( 0.0,  t.y)).rgb;
    float3 i = srcTex.sample(clampSampler, uv + float2( t.x,  t.y)).rgb;

    float3 res = e * 4.0 + (b + d + f + h) * 2.0 + (a + c + g + i);
    return float4(res / 16.0, 1.0);
}

fragment float4 compositeFragment(
    FullscreenVSOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(1)]],
    texture2d<float> sceneHDR [[texture(0)]],
    texture2d<float> bloomTex [[texture(1)]],
    sampler clampSampler [[sampler(1)]]
) {
    float3 hdr = sceneHDR.sample(clampSampler, in.uv).rgb;
    float3 bloom = bloomTex.sample(clampSampler, in.uv).rgb;

    float bloomStrength = frame.toneParams.z;
    float exposure = frame.toneParams.w;
    float edrHeadroom = frame.toneParams.y;

    float3 combined = hdr + bloom * bloomStrength;
    float3 x = combined * exposure;

    // ACES Filmic Tone Mapping -> calibrated linear [0, 1]
    float3 sdr = clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);

    // Controlled EDR specular boost strictly on brightest solar core (macOS XDR displays only)
    float maxComp = max(combined.r, max(combined.g, combined.b));
    float edrMask = smoothstep(1.8, 5.5, maxComp);
    float edrExtra = max(0.0, edrHeadroom - 1.0) * 0.65;
    float3 finalLinear = sdr * (1.0 + edrMask * edrExtra);

    // Subtle spatial dither calibrated for linear light to eliminate banding without snow grain
    float2 px = in.clipPos.xy;
    float dither = (fract(sin(dot(px, float2(12.9898, 78.233))) * 43758.5453) - 0.5);
    finalLinear = max(float3(0.0), finalLinear + dither * max(finalLinear * 0.012, 0.00008));
    return float4(finalLinear, 1.0);
}

// MARK: - 14. Camera-Anchored Eclipse Gold Headline Typography (CoreText Atlas)

struct HeadlineUniforms {
    float4 rectNDC;         // x0, yBot, x1, yTop in Metal NDC [-1, 1]
    float4 sunUvAndGlyphV;  // xy = Sun screen UV, zw = (glyphMinV, glyphMaxV)
    float4 params;          // x = viewAspect, y = brightness, z = edrHeadroom, w = unused
};

struct HeadlineVSOut {
    float4 clipPos [[position]];
    float2 uv;
    float2 screenUV;
};

vertex HeadlineVSOut headlineVertex(
    uint vid [[vertex_id]],
    constant HeadlineUniforms& u [[buffer(1)]]
) {
    constexpr float2 kQuad[6] = {
        float2(0.0, 0.0), float2(1.0, 0.0), float2(1.0, 1.0),
        float2(0.0, 0.0), float2(1.0, 1.0), float2(0.0, 1.0)
    };
    float2 q = kQuad[vid];
    float ndcX = mix(u.rectNDC.x, u.rectNDC.z, q.x);
    float ndcY = mix(u.rectNDC.w, u.rectNDC.y, q.y);

    HeadlineVSOut out;
    out.clipPos = float4(ndcX, ndcY, 0.0, 1.0);
    out.uv = q;
    out.screenUV = float2(ndcX * 0.5 + 0.5, 0.5 - ndcY * 0.5);
    return out;
}

fragment float4 headlineFragment(
    HeadlineVSOut in [[stage_in]],
    constant HeadlineUniforms& u [[buffer(1)]],
    texture2d<float> headlineTex [[texture(0)]],
    sampler clampSampler [[sampler(1)]]
) {
    float cov = headlineTex.sample(clampSampler, in.uv).a;
    float haloRaw = headlineTex.sample(clampSampler, in.uv, level(2.8f)).a;
    float ambientShadow = clamp((haloRaw - cov * 0.85) * 0.22, 0.0, 0.14);

    if (cov < 0.004 && ambientShadow < 0.004) discard_fragment();

    float minV = u.sunUvAndGlyphV.z;
    float maxV = u.sunUvAndGlyphV.w;
    float gY = clamp((in.uv.y - minV) / max(maxV - minV, 0.02), 0.0, 1.0);

    float2 deltaSun = in.screenUV - u.sunUvAndGlyphV.xy;
    deltaSun.x *= max(u.params.x, 0.1);
    float sunBloomBias = exp(-length(deltaSun) * 2.0);

    // Muted translucent champagne-silver mist tailored to dark deep-space ambiance
    float diag = clamp(gY * 0.78 + (in.uv.x - 0.35) * 0.22 - sunBloomBias * 0.16, 0.0, 1.0);
    float3 cTop = float3(0.36, 0.31, 0.24);
    float3 cMid = float3(0.24, 0.19, 0.14);
    float3 cBot = float3(0.13, 0.11, 0.09);
    float3 fillCol = mix(mix(cTop, cMid, smoothstep(0.0, 0.52, diag)), cBot, smoothstep(0.45, 1.0, diag));
    fillCol *= (1.0 + sunBloomBias * 0.16);

    float fillAlpha = cov * clamp(u.params.y, 0.0, 1.0);
    float3 premulShadow = float3(0.004, 0.005, 0.009) * ambientShadow * (1.0 - fillAlpha);
    float3 premulFill = fillCol * fillAlpha;
    float outA = clamp(fillAlpha + ambientShadow * (1.0 - fillAlpha), 0.0, 1.0);
    return float4(premulShadow + premulFill, outA);
}

