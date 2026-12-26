// SPDX-License-Identifier: GPL-2.0-or-later
// The flash images in the SDRAM chip model, where the core has them
// (rtl/mem/flash_store.sv): read, compared and, for benches that do not send
// them through the loader, placed there as the loader leaves them, with the
// scrambled area of CS0 decoded (model/hw/ngage_scramble.h).
#pragma once
#include <cstring>
#include <vector>
#include "sdram_address.h"
#include "sdram_model.h"
#include "../../model/hw/ngage_scramble.h"

constexpr uint32_t FLASH_CS0 = 0x2000000u, FLASH_CS2 = 0x2800000u, FLASH_CS1 = 0x3000000u,
                   FLASH_C = 0x3400000u, FLASH_PMM = 0x3FF0000u;

inline uint16_t mem16(SdramChip &chip, uint32_t at) { return chip.lin(sdram_physical_halfword(at)); }
inline uint8_t mem8(SdramChip &chip, uint32_t at) { return (uint8_t)(mem16(chip, at & ~1u) >> (8 * (at & 1))); }
inline uint32_t mem32(SdramChip &chip, uint32_t at) { return mem16(chip, at) | (uint32_t)mem16(chip, at + 2) << 16; }

inline void mem_put(SdramChip &chip, uint32_t at, const uint8_t *data, size_t n) {
	for (size_t i = 0; i + 1 < n; i += 2) chip.lin(sdram_physical_halfword(at + (uint32_t)i)) = (uint16_t)(data[i] | data[i + 1] << 8);
}
inline std::vector<uint8_t> mem_get(SdramChip &chip, uint32_t at, size_t n) {
	std::vector<uint8_t> v(n);
	for (size_t i = 0; i + 1 < n; i += 2) { uint16_t h = mem16(chip, at + (uint32_t)i); v[i] = (uint8_t)h; v[i + 1] = (uint8_t)(h >> 8); }
	return v;
}
// CS0 as the CPU reads it
inline std::vector<uint8_t> cs0_decoded(std::vector<uint8_t> v) {
	uint32_t first, end;
	if (ngage_scr_window(v.data(), (uint32_t)v.size(), &first, &end) && first) ngage_descramble_buf(&v[first], first, end - first);
	return v;
}
// cs1 is the F4 file: CS1, and CS2 after it on NEM-4
inline void flash_images_put(SdramChip &chip, const std::vector<uint8_t> &cs0, const std::vector<uint8_t> &cs1) {
	constexpr size_t half = 8u << 20;
	std::vector<uint8_t> plain = cs0_decoded(cs0);
	mem_put(chip, FLASH_CS0, plain.data(), plain.size());
	mem_put(chip, FLASH_CS1, cs1.data(), std::min(cs1.size(), half));
	if (cs1.size() > half) mem_put(chip, FLASH_CS2, &cs1[half], cs1.size() - half);
}
