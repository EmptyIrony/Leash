package dev.leash.personal.ui.chat

import android.graphics.Bitmap
import android.graphics.ImageDecoder
import java.nio.ByteBuffer

/**
 * Decodes an image scaled down so no side is beyond [maxPx] (a camera photo or a screenshot must not be decoded at full size for
 * a tile), with its EXIF rotation applied. Null for bytes that are not an image the platform can decode.
 */
fun decodeImage(bytes: ByteArray, maxPx: Int = TILE_DECODE_PX): Bitmap? = try {
    ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
        val (w, h) = decodedSize(info.size.width, info.size.height, maxPx)
        if (w != info.size.width || h != info.size.height) decoder.setTargetSize(w, h)
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE   // drawable on any canvas, and savable
        decoder.isMutableRequired = false
    }
} catch (e: java.io.IOException) { null } catch (e: RuntimeException) { null }

/** Decodes an image file directly from disk without buffering the raw bytes in memory. */
fun decodeImageFile(file: java.io.File, maxPx: Int = TILE_DECODE_PX): Bitmap? = try {
    ImageDecoder.decodeBitmap(ImageDecoder.createSource(file)) { decoder, info, _ ->
        val (w, h) = decodedSize(info.size.width, info.size.height, maxPx)
        if (w != info.size.width || h != info.size.height) decoder.setTargetSize(w, h)
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        decoder.isMutableRequired = false
    }
} catch (e: java.io.IOException) { null } catch (e: RuntimeException) { null }
