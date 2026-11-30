/*
 * SPDX-FileCopyrightText: Copyright (c) 2024-2026 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */
package org.edtp.kavora.sdk;

/**
 * Texture formats for texture creation APIs
 */
public final class TextureFormat {
    /** RGBA 8-bit per channel, linear color space */
    public static final int RGBA8_UNORM = 0;
    
    /** RGBA 8-bit per channel, sRGB color space (gamma corrected) */
    public static final int RGBA8_SRGB = 1;
    
    /** BGRA 8-bit per channel, linear color space */
    public static final int BGRA8_UNORM = 2;
    
    /** BGRA 8-bit per channel, sRGB color space (gamma corrected) */
    public static final int BGRA8_SRGB = 3;

    /** Single channel 8-bit (roughness, metallic, height) */
    public static final int R8_UNORM = 4;

    /** Two channel 8-bit (normal XY) */
    public static final int RG8_UNORM = 5;

    /** RGBA 16-bit half-float (HDR) */
    public static final int RGBA16_SFLOAT = 6;

    /** RGBA 32-bit float (HDR full precision) */
    public static final int RGBA32_SFLOAT = 7;

    /** Single-channel 32-bit float */
    public static final int R32_SFLOAT = 8;

    public static final int BC3_UNORM = 9;
    public static final int BC4_UNORM = 10;
    public static final int BC5_UNORM = 11;

    public static boolean isBlockCompressed(int format) {
        return format == BC3_UNORM || format == BC4_UNORM || format == BC5_UNORM;
    }

    /** Packed byte count for one mip level, including partial compression blocks. */
    public static long mipByteSize(int width, int height, int format) {
        if (width <= 0 || height <= 0) throw new IllegalArgumentException("Invalid texture dimensions");
        if (isBlockCompressed(format)) {
            return Math.multiplyExact(((width + 3L) / 4) * ((height + 3L) / 4), format == BC4_UNORM ? 8 : 16);
        }
        int bytes = bytesPerPixel(format);
        if (bytes == 0) throw new IllegalArgumentException("Invalid texture format");
        return Math.multiplyExact((long) width * height, bytes);
    }

    static int bytesPerPixel(int format) {
        return switch (format) {
            case RGBA8_UNORM, RGBA8_SRGB, BGRA8_UNORM, BGRA8_SRGB, R32_SFLOAT -> 4;
            case R8_UNORM -> 1;
            case RG8_UNORM -> 2;
            case RGBA16_SFLOAT -> 8;
            case RGBA32_SFLOAT -> 16;
            default -> 0;
        };
    }

    private TextureFormat() {}
}
