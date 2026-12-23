// Ordered dithering shared by the terrain, grass and tree shaders, so their dithered fades
// (render distance, camera clearance, model/billboard crossfade) use the same pattern.
#ifndef DITHER_INCLUDED
#define DITHER_INCLUDED

// 4x4 Bayer threshold for the pixel at `frag` (FRAGCOORD.xy), from bit operations (no array
// lookup), in 1/32 .. 31/32: a fade of 0 never discards and a fade of 1 always does.
float dither_threshold(vec2 frag) {
	ivec2 cell = ivec2(frag) & ivec2(3); // Position in the 4x4 pattern.
	int xor_bits = cell.x ^ cell.y;
	// Interleave the bits of (x ^ y) and y in reverse order: the Bayer index 0..15.
	int bayer_index = ((xor_bits & 1) << 3) | ((cell.y & 1) << 2) | (xor_bits & 2) | ((cell.y & 2) >> 1);
	return float(bayer_index) / 16.0 + 1.0 / 32.0;
}

#endif
