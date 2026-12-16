// Text drawn as many offset copies (outline rings, soft shadow) in one pass: the glyph quads of the line are laid
// out by fontstash once, then every copy is the same quads moved by its offset, in a single draw.
//
// Drawing each copy with fonsDrawText repeats the whole layout (UTF-8 decoding, glyph lookup, kerning through
// stb_truetype) and opens a new batch per copy; an outlined label is dozens of copies, which made text
// the main cost of a frame on phones. The result is pixel-identical: same atlas, sampler, pipeline, vertex
// order and colors as gg's own fontstash callback (renderDraw), which draws them.
//
// Uses only the public API of fontstash.h, included before.
#pragma once

#define VELO_TEXT_MAX_GLYPHS 256

// velo_text_copies draws the line `str` (`len` bytes) at (x, y) once per copy: at (x + dx[i] * oscale,
// y + dy[i] * oscale) in color cols[i] (rgba packing), in order (first = bottom). x, y in fontstash (device)
// pixels, the offsets in logical pixels; the font, size and alignment are already set on the context. Returns 0 when the line is too long for the batch: the
// caller then draws it the plain way.
static int velo_text_copies(void* ctx, float x, float y, const char* str, int len,
		const float* dx, const float* dy, const unsigned int* cols, int ncopies, float oscale) {
	FONScontext* fs = (FONScontext*)ctx;
	if (fs == NULL || str == NULL || len <= 0 || ncopies <= 0) {
		return 1;
	}
	FONSquad quads[VELO_TEXT_MAX_GLYPHS];
	int nq = 0;
	FONStextIter it;
	FONSquad q;
	if (!fonsTextIterInit(fs, &it, x, y, str, str + len)) {
		return 1;
	}
	memset(&q, 0, sizeof(q));
	while (fonsTextIterNext(fs, &it, &q)) {
		if (q.x1 > q.x0 && q.y1 != q.y0) { // a glyph without a bitmap (space, missing) leaves no quad
			if (nq == VELO_TEXT_MAX_GLYPHS) {
				return 0;
			}
			quads[nq++] = q;
		}
		memset(&q, 0, sizeof(q));
	}
	// glyphs rasterized just now: mark the atlas for upload, by drawing an empty string (nothing is buffered, it
	// flushes at the end of every call)
	fonsDrawText(fs, x, y, str, str);
	if (nq == 0) {
		return 1;
	}
	if (fs->params.renderDraw == NULL) {
		return 0;
	}
	// same triangles as fonsDrawText with FONS_ZERO_TOPLEFT, handed to gg's own fontstash callback
	float verts[VELO_TEXT_MAX_GLYPHS * 6 * 2], uvs[VELO_TEXT_MAX_GLYPHS * 6 * 2];
	unsigned int colors[VELO_TEXT_MAX_GLYPHS * 6];
	for (int i = 0; i < nq; i++) {
		const FONSquad* g = &quads[i];
		const float t[12] = { g->s0, g->t0, g->s1, g->t1, g->s1, g->t0, g->s0, g->t0, g->s0, g->t1, g->s1, g->t1 };
		memcpy(&uvs[i * 12], t, sizeof(t));
	}
	for (int c = 0; c < ncopies; c++) {
		const float ox = dx[c] * oscale, oy = dy[c] * oscale;
		for (int i = 0; i < nq; i++) {
			const FONSquad* g = &quads[i];
			const float x0 = g->x0 + ox, y0 = g->y0 + oy, x1 = g->x1 + ox, y1 = g->y1 + oy;
			const float v[12] = { x0, y0, x1, y1, x1, y0, x0, y0, x0, y1, x1, y1 };
			memcpy(&verts[i * 12], v, sizeof(v));
		}
		for (int i = 0; i < nq * 6; i++) {
			colors[i] = cols[c];
		}
		fs->params.renderDraw(fs->params.userPtr, verts, uvs, colors, nq * 6);
	}
	return 1;
}
