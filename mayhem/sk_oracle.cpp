// Functional oracle for mayhem/test.sh: loads known assets from Examples/Assets through StereoKit's
// public loaders and prints one "<asset> <facts>" line per asset. test.sh diffs each line against
// mayhem/oracle_expected.txt (known-answer values: subset/vertex/index counts, image sizes, samples).
#include <stereokit.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <vector>
using namespace sk;

static std::vector<uint8_t> read_all(const char *path) {
	std::vector<uint8_t> out;
	FILE *f = fopen(path, "rb");
	if (!f) return out;
	uint8_t buf[65536]; size_t n;
	while ((n = fread(buf, 1, sizeof(buf), f)) > 0) out.insert(out.end(), buf, buf + n);
	fclose(f);
	return out;
}

static void model_facts(const char *dir, const char *file) {
	char path[1024]; snprintf(path, sizeof(path), "%s/%s", dir, file);
	std::vector<uint8_t> d = read_all(path);
	model_t m = model_create_mem(file, d.data(), d.size(), nullptr);
	assets_block_for_priority(INT32_MAX);
	int32_t subsets = m ? model_subset_count(m) : -1;
	long verts = 0, inds = 0;
	for (int32_t i = 0; i < subsets; i++) {
		mesh_t mesh = model_get_mesh(m, i);
		verts += mesh_get_vert_count(mesh); inds += mesh_get_ind_count(mesh);
		mesh_release(mesh);
	}
	bounds_t b = m ? model_get_bounds(m) : bounds_t{};
	printf("%s subsets=%d verts=%ld inds=%ld anims=%d dim=%.3f,%.3f,%.3f\n", file, subsets, verts, inds,
		m ? model_anim_count(m) : -1, b.dimensions.x, b.dimensions.y, b.dimensions.z);
	if (m) model_release(m);
}

static void tex_facts(const char *dir, const char *file) {
	char path[1024]; snprintf(path, sizeof(path), "%s/%s", dir, file);
	std::vector<uint8_t> d = read_all(path);
	tex_t t = tex_create_mem(d.data(), d.size(), true, 10);
	assets_block_for_priority(INT32_MAX);
	printf("%s loaded=%d w=%d h=%d\n", file, t ? (int)(tex_asset_state(t) > 0) : -1,
		t ? tex_get_width(t) : -1, t ? tex_get_height(t) : -1);
	if (t) tex_release(t);
}

static void sound_facts(const char *dir, const char *file) {
	char path[1024]; snprintf(path, sizeof(path), "%s/%s", dir, file);
	sound_t s = sound_create(path);
	uint64_t total = s ? sound_total_samples(s) : 0;
	printf("%s loaded=%d total=%llu\n", file, s != nullptr, (unsigned long long)total);
	if (s) sound_release(s);
}

int main(int argc, char **argv) {
	const char *dir = argc > 1 ? argv[1] : "Examples/Assets";
	sk_settings_t settings = {};
	settings.app_name = "sk_oracle"; settings.mode = app_mode_offscreen; settings.log_filter = log_error;
	if (!sk_init(settings)) { printf("sk_init failed\n"); return 1; }
	model_facts(dir, "cube.obj");
	model_facts(dir, "suzanne.obj");
	model_facts(dir, "suzanne_bin.stl");
	model_facts(dir, "suzanne_ascii.stl");
	model_facts(dir, "Radio.glb");
	model_facts(dir, "Cosmonaut.glb");
	tex_facts(dir, "test.png");
	tex_facts(dir, "metal_plate_diff.jpg");
	tex_facts(dir, "old_depot.hdr");
	sound_facts(dir, "BlipNoise.wav");
	fflush(stdout);
	sk_shutdown();
	return 0;
}
