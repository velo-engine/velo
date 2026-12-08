// Text drawn as many offset copies (outline rings, soft shadow) in one pass: the glyph quads of the line are laid
// out by fontstash once, then every copy is the same quads moved by its offset, in a single sokol_gl batch.
//
// Drawing each copy with fonsDrawText repeats the whole layout (UTF-8 decoding, glyph lookup, kerning through
// stb_truetype) and opens a new sokol_gl batch per copy; an outlined label is dozens of copies, which made text
// the main cost of a frame on phones. The result is pixel-identical: same atlas, sampler, pipeline, vertex
// order and colors as sokol_fontstash's own renderDraw (see _sfons_render_draw).
//
// Needs the fontstash and sokol_fontstash implementations in the same C file (V compiles one), included before.
#pragma once

#define VELO_TEXT_MAX_GLYPHS 256

// velo_text_copies draws the line `str` (`len` bytes) at (x, y) once per copy: at (x + dx[i] * oscale,
// y + dy[i] * oscale) in color cols[i] (sfons_rgba packing), in order (first = bottom). x, y in fontstash (device)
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
	// glyphs rasterized just now: mark the atlas for upload, as fonsDrawText does (nothing is buffered, it
	// flushes at the end of every call)
	fons__flush(fs);
	if (nq == 0) {
		return 1;
	}
	_sfons_t* sf = (_sfons_t*)fs->params.userPtr;
	if (sf == NULL) {
		return 0;
	}
	sgl_enable_texture();
	sgl_texture(sf->img, sf->smp);
	sgl_push_pipeline();
	sgl_load_pipeline(sf->pip);
	sgl_begin_triangles();
	for (int c = 0; c < ncopies; c++) {
		const float ox = dx[c] * oscale, oy = dy[c] * oscale;
		const unsigned int col = cols[c];
		for (int i = 0; i < nq; i++) {
			const FONSquad* g = &quads[i];
			const float x0 = g->x0 + ox, y0 = g->y0 + oy, x1 = g->x1 + ox, y1 = g->y1 + oy;
			// same triangles as fonsDrawText with FONS_ZERO_TOPLEFT
			sgl_v2f_t2f_c1i(x0, y0, g->s0, g->t0, col);
			sgl_v2f_t2f_c1i(x1, y1, g->s1, g->t1, col);
			sgl_v2f_t2f_c1i(x1, y0, g->s1, g->t0, col);
			sgl_v2f_t2f_c1i(x0, y0, g->s0, g->t0, col);
			sgl_v2f_t2f_c1i(x0, y1, g->s0, g->t1, col);
			sgl_v2f_t2f_c1i(x1, y1, g->s1, g->t1, col);
		}
	}
	sgl_end();
	sgl_pop_pipeline();
	sgl_disable_texture();
	return 1;
}
