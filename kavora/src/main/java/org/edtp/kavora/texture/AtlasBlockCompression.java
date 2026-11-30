/* SPDX-License-Identifier: Apache-2.0 */
package org.edtp.kavora.texture;

import org.edtp.kavora.asset.KavoraTexture;
import org.edtp.kavora.sdk.TextureFormat;
import org.edtp.kavora.sdk.TexturePurpose;
import org.edtp.kavora.util.DirectBufferPool;
import org.lwjgl.stb.STBDXT;
import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.MemoryUtil;

import java.nio.ByteBuffer;

/** Encodes authored mip chains for immutable, linear material atlases. */
public final class AtlasBlockCompression {
    public enum Encoding {
        SSS_ALBEDO(TextureFormat.BC3_UNORM, TexturePurpose.DATA, 4, 16),
        SSS_THICKNESS(TextureFormat.BC4_UNORM, TexturePurpose.DATA, 1, 8),
        ROUGHNESS_METALLIC(TextureFormat.BC5_UNORM, TexturePurpose.ROUGHNESS_METALLIC, 2, 16),
        NORMAL(TextureFormat.BC5_UNORM, TexturePurpose.NORMAL_OTH, 2, 16);

        final int format;
        final int purpose;
        final int channels;
        final int blockBytes;

        Encoding(int format, int purpose, int channels, int blockBytes) {
            this.format = format;
            this.purpose = purpose;
            this.channels = channels;
            this.blockBytes = blockBytes;
        }
    }

    record Mips(ByteBuffer bytes, int count) {}

    private AtlasBlockCompression() {}

    public static KavoraTexture create(byte[] pixels, int width, int height, Encoding encoding) {
        // The uncompressed texture cache can already collapse uniform scalar images.
        if (encoding == Encoding.ROUGHNESS_METALLIC || encoding == Encoding.SSS_THICKNESS) {
            int channels = encoding.channels;
            int i = channels;
            while (i < pixels.length && pixels[i] == pixels[i % channels]) i++;
            if (i == pixels.length) {
                ByteBuffer texel = DirectBufferPool.acquire(channels);
                texel.put(pixels, 0, channels).flip();
                int format = channels == 2 ? TextureFormat.RG8_UNORM : TextureFormat.R8_UNORM;
                return new KavoraTexture(1, 1, format, encoding.purpose, texel, true);
            }
        }
        Mips mips = encode(pixels, width, height, encoding);
        return new KavoraTexture(width, height, encoding.format, encoding.purpose, mips.bytes(), true, mips.count());
    }

    /** The input is discarded by the caller. Normal conversion and reduction reuse its storage. */
    static Mips encode(byte[] pixels, int width, int height, Encoding encoding) {
        int levels = Integer.SIZE - Integer.numberOfLeadingZeros(Math.max(width, height));
        int bytes = 0;
        for (int mip = 0; mip < levels; mip++) {
            bytes = Math.addExact(bytes, Math.toIntExact(TextureFormat.mipByteSize(
                    Math.max(1, width >> mip), Math.max(1, height >> mip), encoding.format)));
        }
        if (encoding == Encoding.NORMAL) {
            for (int i = 0; i < width * height; i++) {
                float x = unormToSigned(pixels[4 * i]);
                float y = -unormToSigned(pixels[4 * i + 1]);
                float z = unormToSigned(pixels[4 * i + 2]);
                encodeNormal(pixels, 2 * i, x, y, z);
            }
        }

        ByteBuffer output = DirectBufferPool.acquire(bytes);
        try (MemoryStack stack = MemoryStack.stackPush()) {
            ByteBuffer block = stack.malloc(64);
            int offset = 0;
            long address = MemoryUtil.memAddress(output);
            for (int mip = 0; mip < levels; mip++) {
                offset = encodeLevel(pixels, width, height, encoding, block, address, offset);
                if (mip + 1 < levels) {
                    int nextWidth = Math.max(1, width / 2), nextHeight = Math.max(1, height / 2);
                    reduce(pixels, width, height, nextWidth, nextHeight, encoding);
                    width = nextWidth;
                    height = nextHeight;
                }
            }
            output.limit(offset);
            return new Mips(output, levels);
        } catch (RuntimeException | Error e) {
            DirectBufferPool.release(output);
            throw e;
        }
    }

    private static int encodeLevel(byte[] pixels, int width, int height, Encoding encoding,
                                   ByteBuffer block, long output, int offset) {
        int channels = encoding.channels;
        long input = MemoryUtil.memAddress(block);
        for (int y = 0; y < height; y += 4) {
            for (int x = 0; x < width; x += 4) {
                int columns = Math.min(4, width - x);
                for (int dy = 0; dy < 4; dy++) {
                    int src = (Math.min(y + dy, height - 1) * width + x) * channels;
                    int dst = dy * 4 * channels;
                    block.put(dst, pixels, src, columns * channels);
                    for (int dx = columns; dx < 4; dx++) {
                        block.put(dst + dx * channels, pixels, src + (columns - 1) * channels, channels);
                    }
                }
                long target = output + offset;
                switch (encoding) {
                    case SSS_ALBEDO -> STBDXT.nstb_compress_dxt_block(target, input, 1, STBDXT.STB_DXT_HIGHQUAL);
                    case SSS_THICKNESS -> STBDXT.nstb_compress_bc4_block(target, input);
                    case ROUGHNESS_METALLIC, NORMAL -> STBDXT.nstb_compress_bc5_block(target, input);
                }
                offset += encoding.blockBytes;
            }
        }
        return offset;
    }

    /** Matches the GPU mip footprint, including odd dimensions at the end of the chain. */
    private static void reduce(byte[] pixels, int width, int height, int nextWidth, int nextHeight,
                               Encoding encoding) {
        int channels = encoding.channels;
        for (int y = 0; y < nextHeight; y++) {
            int y0 = y * height / nextHeight, y1 = (y + 1) * height / nextHeight;
            for (int x = 0; x < nextWidth; x++) {
                int x0 = x * width / nextWidth, x1 = (x + 1) * width / nextWidth;
                int dst = (y * nextWidth + x) * channels;
                if (encoding == Encoding.NORMAL) {
                    float sx = 0f, sy = 0f, sz = 0f;
                    for (int row = y0; row < y1; row++) {
                        for (int column = x0; column < x1; column++) {
                            int src = (row * width + column) * channels;
                            float u = unormToSigned(pixels[src]), v = unormToSigned(pixels[src + 1]);
                            float nx = (u + v) * 0.5f, ny = (u - v) * 0.5f;
                            float nz = Math.max(0f, 1f - Math.abs(nx) - Math.abs(ny));
                            float invLength = 1f / (float) Math.sqrt(nx * nx + ny * ny + nz * nz);
                            sx += nx * invLength;
                            sy += ny * invLength;
                            sz += nz * invLength;
                        }
                    }
                    encodeNormal(pixels, dst, sx, sy, sz);
                } else {
                    int count = (y1 - y0) * (x1 - x0);
                    for (int channel = 0; channel < channels; channel++) {
                        int sum = 0;
                        for (int row = y0; row < y1; row++) {
                            for (int column = x0; column < x1; column++) {
                                sum += pixels[(row * width + column) * channels + channel] & 255;
                            }
                        }
                        pixels[dst + channel] = (byte) ((sum + count / 2) / count);
                    }
                }
            }
        }
    }

    private static float unormToSigned(byte value) {
        return (value & 255) / 255f * 2f - 1f;
    }

    private static void encodeNormal(byte[] output, int offset, float x, float y, float z) {
        float sum = Math.abs(x) + Math.abs(y) + Math.max(0f, z);
        output[offset] = octahedralByte(x + y, sum);
        output[offset + 1] = octahedralByte(x - y, sum);
    }

    private static byte octahedralByte(float value, float sum) {
        if (sum < 1e-20f) return (byte) 128;
        return (byte) Math.round(Math.clamp(value / sum * 0.5f + 0.5f, 0f, 1f) * 255f);
    }
}
