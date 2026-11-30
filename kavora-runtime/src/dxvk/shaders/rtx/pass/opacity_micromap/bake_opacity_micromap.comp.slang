/*
* Copyright (c) 2022-2024, NVIDIA CORPORATION. All rights reserved.
*
* Permission is hereby granted, free of charge, to any person obtaining a
* copy of this software and associated documentation files (the "Software"),
* to deal in the Software without restriction, including without limitation
* the rights to use, copy, modify, merge, publish, distribute, sublicense,
* and/or sell copies of the Software, and to permit persons to whom the
* Software is furnished to do so, subject to the following conditions:
*
* The above copyright notice and this permission notice shall be included in
* all copies or substantial portions of the Software.
*
* THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
* IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
* FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
* THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
* LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
* FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
* DEALINGS IN THE SOFTWARE.
*/
#include "bake_opacity_micromap_binding_indices.h"

#include "bake_opacity_micromap_rtx_dependencies.slangh"
#include "bake_opacity_micromap_utils.slangh"

layout(binding = BINDING_BAKE_OPACITY_MICROMAP_CONSTANTS)
ConstantBuffer<BakeOpacityMicromapArgs> cb;

[allow("parameterBindingsOverlap")]
layout(set = BINDING_SET_BINDLESS_RAW_BUFFER, binding = 0) 
StructuredBuffer<float> Geometries[];

[allow("parameterBindingsOverlap")]
layout(set = BINDING_SET_BINDLESS_RAW_BUFFER, binding = 0)
StructuredBuffer<uint16_t> Indices[];

[allow("parameterBindingsOverlap")]
layout(set = BINDING_SET_BINDLESS_RAW_BUFFER, binding = 0)
StructuredBuffer<uint32_t> Indices32[];


layout(binding = BINDING_BAKE_OPACITY_MICROMAP_TEXCOORD_INPUT)
StructuredBuffer<float> Texcoords;

layout(binding = BINDING_BAKE_OPACITY_MICROMAP_OPACITY_INPUT)
Sampler2D Opacity;      

layout(binding = BINDING_BAKE_OPACITY_MICROMAP_SECONDARY_OPACITY_INPUT)
Sampler2D SecondaryOpacity;

layout(binding = BINDING_BAKE_OPACITY_MICROMAP_BINDING_SURFACE_DATA_INPUT) 
StructuredBuffer<Surface> Surfaces;

layout(binding = BINDING_BAKE_OPACITY_MICROMAP_ARRAY_OUTPUT)
RWStructuredBuffer<uint8_t> OpacityMicromapArray;

void loadVertexData(uint triIdx, Surface surface, out float2 vertexTexcoords[3], out float16_t vertexOpacities[3]) 
{
  for (uint i = 0; i < 3; i++) 
  {
    uint index;

    const uint indexIndex = (triIdx + cb.triangleOffset) * 3 + i + surface.firstIndex;

    if (surface.indexBufferIndex != BINDING_INDEX_INVALID)
    {
      const uint indexBufferIndex = surface.indexBufferIndex;

      if (surface.indexStride == 4)
      {
        index = BUFFER_ARRAY(Indices32, indexBufferIndex, indexIndex);
      }
      else
      {
        index = BUFFER_ARRAY(Indices, indexBufferIndex, indexIndex);
      }
    }
    else
    {
      index = indexIndex;
    }

    // Get texcoords
    uint quadMaterialElement = 0;
    if (surface.quadAttributes)
    {
      const uint vertexElement = (surface.positionOffset + index * uint(surface.positionStride)) / 4;
      const uint vertexBuffer = surface.positionBufferIndex;
        const uint materialElement = surface.color0Offset / 4 + (index >> 2);
        const uint material = floatBitsToUint(BUFFER_ARRAY(Geometries, surface.color0BufferIndex, materialElement));
      quadMaterialElement = surface.texcoordOffset / 4 + material * 10;
      const uint table = surface.texcoordBufferIndex;
      const uint axis = floatBitsToUint(BUFFER_ARRAY(Geometries, table, quadMaterialElement + 9));
      const float s = BUFFER_ARRAY(Geometries, vertexBuffer, vertexElement + (axis + 1) % 3);
      const float t = BUFFER_ARRAY(Geometries, vertexBuffer, vertexElement + (axis + 2) % 3);
      const float2 origin = float2(BUFFER_ARRAY(Geometries, table, quadMaterialElement), BUFFER_ARRAY(Geometries, table, quadMaterialElement + 1));
      const float2 ds = float2(BUFFER_ARRAY(Geometries, table, quadMaterialElement + 2), BUFFER_ARRAY(Geometries, table, quadMaterialElement + 3));
      const float2 dt = float2(BUFFER_ARRAY(Geometries, table, quadMaterialElement + 4), BUFFER_ARRAY(Geometries, table, quadMaterialElement + 5));
      vertexTexcoords[i] = origin + ds * s + dt * t;
    }
    else
    {
      const uint texcoordIndex = (cb.texcoordOffset + index * cb.texcoordStride) / 4;
      vertexTexcoords[i] = float2(Texcoords[texcoordIndex], Texcoords[texcoordIndex + 1]);
    }

    // Apply texture transform (FF)
    vertexTexcoords[i] = mul(surface.textureTransform, float4(vertexTexcoords[i], 1.f, 1.f)).xy;

    // Get opacity
    vertexOpacities[i] = 1.0f;

    if (surface.color0BufferIndex != BINDING_INDEX_INVALID)
    {
      const uint color0BufferIndex = surface.color0BufferIndex;
      const uint color0ElementIndex = (surface.color0Offset + index * uint(surface.color0Stride)) / 4;

      // VK_FORMAT_B8G8R8A8_UNORM
      const uint colorBits = surface.quadAttributes
        ? floatBitsToUint(BUFFER_ARRAY(Geometries, surface.texcoordBufferIndex, quadMaterialElement + 8))
        : floatBitsToUint(BUFFER_ARRAY(Geometries, color0BufferIndex, color0ElementIndex));

      vertexOpacities[i] = unorm8ToF16(uint8_t(colorBits >> 24));
    }
  }
}

float resolveBakedOpacity(float opacity, Surface surface, float vertexOpacity)
{
  if (cb.isOpaqueMaterial && cb.applyVertexAndTextureOperations)
  {
    opacity = surfaceTextureAlpha(surface, opacity, vertexOpacity);
    float emissiveBlendOverrideInfluence = 0.0f;
    calcOpaqueSurfaceMaterialOpacity(vec3(0.0f), opacity, surface, opacity, emissiveBlendOverrideInfluence);
  }
  return opacity;
}

vec4 sampleColorOpacityTexture(Sampler2D textureSampler, float2 texcoords)
{
  return textureSampler.SampleLevel(texcoords, 0);
}

vec4 sampleColorOpacityRaw(float2 texcoords)
{
  vec4 colorOpacity = sampleColorOpacityTexture(Opacity, texcoords);

  if (cb.isRayPortalMaterial)
  {
    // TODO: match RT resolve transparency calculation for portals, handle animation
    // For now take the max opacity from both textures
    colorOpacity.a = max(colorOpacity.a, sampleColorOpacityTexture(SecondaryOpacity, texcoords).a);
  }
  
  return colorOpacity;
}

float sampleOpacity(float2 texcoords, Surface surface, float3 bary, float16_t vertexOpacities[3])
{
  return resolveBakedOpacity(sampleColorOpacityRaw(texcoords).a, surface, interpolateHitAttribute(vertexOpacities, bary));
}

// Samples opacity for a micro triangle with conservative estimation
// Samples a lod 0 texture quad that fully covers the uTriangle finding min and max opacities
void sampleOpacityConservative(Surface surface,
                              float2 microTriangleVertexTexcoords[3], 
                              float3 microTriangleVertexBarys[3],
                              float16_t vertexOpacities[3],
                              out float minOpacity,
                              out float maxOpacity)
{
  // Find texcoord bbox for the utriangle
  float2 texcoordsMin = calculateTriangleTexcoordBBoxMin(microTriangleVertexTexcoords);
  float2 texcoordsMax = calculateTriangleTexcoordBBoxMax(microTriangleVertexTexcoords);
  
  // Check for invalid values should garbage texcoord data be fed in
  if (!isValidValue(texcoordsMin) || !isValidValue(texcoordsMax))
  {
    minOpacity = 0;
    maxOpacity = 1;
    return;
  }
  
  // Align bbox to actual texel centers that fully cover the bbox 
  // Align with a top left pixel relative to the bbox min
  const float2 texcoordsIndexMin = floor(texcoordsMin * cb.textureResolution - 0.5);  
  // Align with a bottom right pixel relative to the bbox max
  const float2 texcoordsIndexMax = floor(texcoordsMax * cb.textureResolution + 0.5);
  
  // Calculate number of texels in the given texcoord bbox
  // +1: include the end point of the bbox
  const float2 texelSampleDimsFloat = texcoordsIndexMax - texcoordsIndexMin + 1;
  const uint2 texelSampleDims = texelSampleDimsFloat;
  texcoordsMin = (texcoordsIndexMin + 0.5) * cb.rcpTextureResolution;

  // Check for sampling count overflow
  if (// Check float variant to be within valid range first to handle integer overflow case
      texelSampleDimsFloat.x > cb.conservativeEstimationMaxTexelTapsPerMicroTriangle ||
      texelSampleDimsFloat.y > cb.conservativeEstimationMaxTexelTapsPerMicroTriangle ||
      texelSampleDims.x * texelSampleDims.y > cb.conservativeEstimationMaxTexelTapsPerMicroTriangle)
  {
    // Sampling budget overflowed, mark the microtriangle state as unknown/anyHit
    minOpacity = 0;
    maxOpacity = 1;
    return;
  }

  // Go through all texels within the texcoord bbox, sampling at their centers and calculating the min max opacity
  float minTextureOpacity = 1.0f;
  float maxTextureOpacity = 0.0f;
  for (uint v = 0; v < texelSampleDims.y; v++)
  {
    for (uint u = 0; u < texelSampleDims.x; u++)
    {
      const float2 texcoords = texcoordsMin + uint2(u, v) * cb.rcpTextureResolution;
      
      const float opacity = sampleColorOpacityRaw(texcoords).a;
      minTextureOpacity = min(opacity, minTextureOpacity);
      maxTextureOpacity = max(opacity, maxTextureOpacity);
    }
  }

  // Vertex alpha and filtered texture alpha have independent bounds.
  float minVertexOpacity = 1.0f;
  float maxVertexOpacity = 0.0f;
  [unroll]
  for (uint i = 0; i < 3; ++i)
  {
    const float opacity = interpolateHitAttribute(vertexOpacities, microTriangleVertexBarys[i]);
    minVertexOpacity = min(opacity, minVertexOpacity);
    maxVertexOpacity = max(opacity, maxVertexOpacity);
  }
  const float lower = resolveBakedOpacity(minTextureOpacity, surface, minVertexOpacity);
  const float upper = resolveBakedOpacity(maxTextureOpacity, surface, maxVertexOpacity);
  minOpacity = min(lower, upper);
  maxOpacity = max(lower, upper);
}

enum OpacityState 
{
  // Values match those of VkOpacityMicromapSpecialIndexEXT
  Transparent = 0,   
  Opaque = 1,
  UnknownTransparent = 2,
  UnknownOpaque = 3, 
};

#define OMM_2_STATE_UNKNOWN_STATE OpacityState::Opaque
#define OMM_4_STATE_UNKNOWN_STATE OpacityState::UnknownTransparent

OpacityState getOpacityState(float opacity)
{
  if (opacity <= cb.resolveTransparencyThreshold)
  {
    return OpacityState::Transparent;
  }
  else if (opacity >= cb.resolveOpaquenessThreshold)
  {
    return OpacityState::Opaque;
  }
  else if (cb.is2StateOMMFormat)
  {
    return OMM_2_STATE_UNKNOWN_STATE;
  }
  else
  {
    return OMM_4_STATE_UNKNOWN_STATE;
  }
}

OpacityState calculateOpacityMicromapValue(float minOpacity, float maxOpacity)
{
  OpacityState minOpacityState = getOpacityState(minOpacity);
  OpacityState maxOpacityState = getOpacityState(maxOpacity);

  OpacityState mixedOpacityState = cb.is2StateOMMFormat ? OMM_2_STATE_UNKNOWN_STATE : OMM_4_STATE_UNKNOWN_STATE;

  return minOpacityState == maxOpacityState ? minOpacityState : mixedOpacityState;
}

OpacityState calculateOpacityMicromapValue(uint uIdx, float rcpNumSubdivisions, Surface surface, float2 vertexTexcoords[3], float16_t vertexOpacities[3])
{
  float2 microTriangleCenterTexcoord;
  float2 microTriangleVertexTexcoords[3];
  float3 microTriangleCenterBary;
  float3 microTriangleVertexBarys[3];
  
  micromeshDistToTexcoord(uIdx, cb.subdivisionLevel, rcpNumSubdivisions, vertexTexcoords,
                          microTriangleCenterTexcoord, microTriangleVertexTexcoords, 
                          microTriangleCenterBary, microTriangleVertexBarys);
                          
  float maxOpacity;
  float minOpacity;

  if (cb.useConservativeEstimation)
  {
    sampleOpacityConservative(surface, 
                              microTriangleVertexTexcoords, microTriangleVertexBarys,
                              vertexOpacities,
                              minOpacity, maxOpacity); 
  }
  else 
  {
    // Center tap with LOD given microtriangle diameter
    float opacity = sampleOpacity(microTriangleCenterTexcoord, surface, microTriangleCenterBary, vertexOpacities);
  
    maxOpacity = opacity;
    minOpacity = opacity;
  
    // Taps at corners of the microtriangle at lod 0
    for (uint i = 0; i < 3; i++) 
    { 
      opacity = sampleOpacity(microTriangleVertexTexcoords[i], surface, microTriangleVertexBarys[i], vertexOpacities);

      minOpacity = min(opacity, minOpacity);
      maxOpacity = max(opacity, maxOpacity);
    }
  }

  return calculateOpacityMicromapValue(minOpacity, maxOpacity);
}

[shader("compute")]
[numthreads(BAKE_OPACITY_MICROMAP_NUM_THREAD_PER_COMPUTE_BLOCK, 1, 1)]
void main(uint globalId: SV_DispatchThreadID, uint groupId : SV_GroupID, uint threadId : SV_GroupThreadID)
{
  if (globalId >= cb.numActiveThreads)
  {
    return;
  }

  const uint numBitsPerMicroTriangle = cb.is2StateOMMFormat ? 1 : 2;
  const uint numSubdivisionsPerEdge = 1 << cb.subdivisionLevel;
  const float rcpNumSubdivisions = 1.f / numSubdivisionsPerEdge;
  
  // log2(number of uTri per 32-bit output word), so 5 (32 tris) when each uTri output 1 bit, or 4 (16 tris) when each uTri outputs 2 bits
  const uint numTrisPerThread = cb.numMicroTrianglesPerThread;
  
  const uint globalThreadlIdx = cb.threadIndexOffset + globalId;
  const uint triIdx = globalThreadlIdx * numTrisPerThread / cb.numMicroTrianglesPerTriangle;
  
  float2 vertexTexcoords[3];
  float16_t vertexOpacities[3];
  loadVertexData(triIdx, cb.surface, vertexTexcoords, vertexOpacities);
  
  uint8_t compactResult = 0;
  for (uint i=0; i<numTrisPerThread; i++)
  {
    const uint sharedResultOffset = (i << (numBitsPerMicroTriangle - 1));
  
    const uint uIdx = (globalThreadlIdx * numTrisPerThread + i) - triIdx * cb.numMicroTrianglesPerTriangle;

    // Calculate opacity micromap value for the u-triangle processed by this thread
    const uint8_t ommValue = (uint8_t)calculateOpacityMicromapValue(uIdx, rcpNumSubdivisions, cb.surface, vertexTexcoords, vertexOpacities);

    compactResult |= ommValue << sharedResultOffset;
  }
  OpacityMicromapArray[cb.threadIndexOffset + globalId] = compactResult;
}
