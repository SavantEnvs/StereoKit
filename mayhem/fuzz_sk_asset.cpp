// libFuzzer harness over StereoKitC's public asset loaders.
//
// One source, compiled once per format with -DSK_FUZZ_<KIND> (see mayhem/build.sh):
//   SK_FUZZ_MODEL  model_create_mem(<name>.<SK_FUZZ_EXT>, data, size)  -> OBJ / glTF+GLB / PLY / STL
//   SK_FUZZ_TEX    tex_create_mem(data, size)                          -> stb_image, QOI, HDR, KTX2
//   SK_FUZZ_SHADER shader_create_mem(data, size)                       -> .sks container + GL upload
//   SK_FUZZ_KTX2   tex_create_mem's KTX2 info -> decode sequence        -> KTX2 transcoder only
//   SK_FUZZ_SOUND  sound_create(<tmp file>)                            -> miniaudio wav/mp3/flac decoders
//
// StereoKit is initialized once (offscreen app mode: headless EGL via Mesa, null audio backend) in
// LLVMFuzzerInitialize. State kept across inputs on purpose: the engine itself (GL context, asset
// thread, builtin assets). Every asset an input creates is released before returning, and assets
// that are cached by id (glTF sub-assets keyed on the model file name, sounds keyed on the file
// path) get a fresh per-input name so a later input can never be served an earlier input's asset.
#include <stereokit.h>
#if defined(SK_FUZZ_KTX2)
#include "sk_memory.h"
#include "asset_types/texture_compression.h"
#endif

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <vector>

using namespace sk;

static uint64_t g_counter = 0;

extern "C" int LLVMFuzzerInitialize(int *argc, char ***argv) {
	(void)argc; (void)argv;
	sk_settings_t settings = {};
	settings.app_name   = "sk_fuzz";
	settings.mode       = app_mode_offscreen;
	settings.log_filter = log_error;
	if (!sk_init(settings)) {
		fprintf(stderr, "sk_init failed\n");
		abort();
	}
	return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
	g_counter++;
	// The loaders take a mutable buffer; give them a private copy (never the fuzzer's own buffer).
	// Like platform_read_file (platforms/platform.cpp), which model_create_file/tex_create_file use to
	// read a file before handing it to these same *_create_mem loaders, the buffer carries one extra
	// NUL byte past `size` (text loaders such as model_obj.cpp rely on it); `size` itself is unchanged.
	size_t alloc = size + 1;
#if defined(SK_FUZZ_STL_PAD_HEADER)
	// Known upstream bug, kept out of the way on purpose: model_stl.cpp modelfmt_stl_binary_flat reads
	// the 84-byte binary-STL header with no size check, so EVERY input shorter than 84 bytes that does
	// not start with "solid" (the empty input included) is a heap over-read there. libFuzzer would stop
	// on its very first (empty) input and never fuzz the rest of the loader. Zero-padding the private
	// buffer to the header size (the `size` passed to the loader is unchanged) lets those inputs parse
	// as a 0-triangle binary STL; everything past the header (tri_count vs size, text STL) is fuzzed as is.
	if (alloc < 84 + 1) alloc = 84 + 1;
#endif
	std::vector<uint8_t> copy(alloc, 0);
	if (size) memcpy(copy.data(), data, size);
	void *buf = copy.data();

#if defined(SK_FUZZ_MODEL)
	char name[64];
	snprintf(name, sizeof(name), "fuzz_%llu." SK_FUZZ_EXT, (unsigned long long)g_counter);
	model_t model = model_create_mem(name, buf, size, nullptr);
	if (model) {
		// Textures referenced by the model load on the asset thread; let them finish.
		assets_block_for_priority(INT32_MAX);
		int32_t subsets = model_subset_count(model);
		for (int32_t i = 0; i < subsets; i++) {
			mesh_t mesh = model_get_mesh(model, i);
			if (mesh) {
				(void)mesh_get_vert_count(mesh);
				(void)mesh_get_ind_count(mesh);
				mesh_release(mesh);
			}
		}
		(void)model_get_bounds(model);
		(void)model_anim_count(model);
		model_release(model);
	}
#elif defined(SK_FUZZ_TEX)
	tex_t tex = tex_create_mem(buf, size, true, 10);
	if (tex) {
		assets_block_for_priority(INT32_MAX);
		if (tex_asset_state(tex) == asset_state_loaded) {
			(void)tex_get_width(tex);
			(void)tex_get_height(tex);
		}
		tex_release(tex);
	}
#elif defined(SK_FUZZ_KTX2)
	// The KTX2 part of what tex_create_mem runs on its asset thread (asset_types/texture.cpp), without
	// the stb_image / QOI front end that fuzz_tex covers, and in the caller's order:
	//   tex_load_image_info: ktx2_info, else basisu_info (an upstream stub that always returns false,
	//                        texture_compression.cpp), else the texture fails and no decode runs;
	//   tex_load_image_data: ktx2_decode, and only if that fails, basisu_decode on the same buffer.
	// So basisu_decode is reached only after ktx2_info accepted the input, exactly as through the
	// public API. Like the caller, the per-layer output array is sized from the layer count the info
	// phase reported (texture.cpp: color_data = file_count * color_array_count).
	tex_type_   type   = tex_type_image;
	tex_format_ format = tex_format_none;
	int32_t width = 0, height = 0, array_count = 0, mip_count = 0;
	bool info_ok = ktx2_info(buf, size, &type, &format, &width, &height, &array_count, &mip_count)
	            || basisu_info(buf, size, &format, &width, &height, &array_count, &mip_count);
	if (info_ok && array_count > 0) {
		std::vector<void *> layers((size_t)array_count, nullptr);
		type = tex_type_image;
		if (ktx2_decode(buf, size, &type, &format, &width, &height, &array_count, &mip_count, layers.data())) {
			for (void *layer : layers) sk_free(layer);
		} else if (basisu_decode(buf, size, &format, &width, &height, &array_count, &mip_count, layers.data())) {
			sk_free(layers[0]);
		}
	}
#elif defined(SK_FUZZ_SHADER)
	shader_t shader = shader_create_mem(buf, size);
	if (shader) {
		(void)shader_get_name(shader);
		material_t mat = material_create(shader);
		if (mat) {
			(void)material_get_param_count(mat);
			material_release(mat);
		}
		shader_release(shader);
	}
#elif defined(SK_FUZZ_SOUND)
	// sound_create only reads files; stage the input in the scratch dir under a unique name.
	const char *tmp = getenv("TMPDIR");
	if (!tmp || !*tmp) tmp = "/tmp";
	char path[512];
	snprintf(path, sizeof(path), "%s/sk_fuzz_%d_%llu." SK_FUZZ_EXT, tmp, (int)getpid(), (unsigned long long)g_counter);
	FILE *f = fopen(path, "wb");
	if (!f) return 0;
	if (size) fwrite(data, 1, size, f);
	fclose(f);
	sound_t sound = sound_create(path);
	unlink(path);
	if (sound) {
		uint64_t total = sound_total_samples(sound);
		float samples[4096];
		uint64_t want = total < 4096 ? total : 4096;
		if (want) (void)sound_read_samples(sound, samples, want);
		sound_release(sound);
	}
#else
#error "define one of SK_FUZZ_MODEL / SK_FUZZ_TEX / SK_FUZZ_KTX2 / SK_FUZZ_SHADER / SK_FUZZ_SOUND"
#endif
	return 0;
}
