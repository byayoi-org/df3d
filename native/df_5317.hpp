#pragma once
namespace df {
// Steam 53.17 PE, corroborated by dfcn/data/extracted/fortress-recenter-5317.
// Non-static fields are MSVC layout offsets from dfcn/src/native_history_layouts.inc.
constexpr char sha[] = "3436f0553d6fa17b25716f8b1f034b52e3d9dc30be7f3ddac67cd0ff731d7b16";
constexpr Addr world = 0x23f3970, plot = 0x23b36b0, game = 0x18be234, pause = 0x18f92a6;
constexpr Addr engravings = 0x78, units = 0x13bd8, buildings = 0x1ca20, items = 0x13f60;
constexpr Addr dry_trees = 0x1de20, wet_trees = 0x1de38;
constexpr Addr index = 0x116bb8, dim = 0x116bec, view = 0x134b94, save = 0x26d468;
constexpr Addr frame = 0x134c10, fires = engravings + 6 * 24;
constexpr Addr world_data = 0x11a668, underground_regions = 0x250;
constexpr Addr global_feature = 0x3c, map_edge_distance = 0x15a0;
// building_actual and building_civzonest both follow the 0x120-byte building base.
constexpr Addr contents = 0x128, display_items = 0x148, furnace_kind = 0x162;
// building_actual ends at 0x148. Both bed squad fields and the aligned
// table/seat flag occupy eight bytes before building_users.unit and .mode.
constexpr Addr furniture_users = 0x150, furniture_modes = furniture_users + 24;
constexpr Addr zone_users = 0x120, zone_kind = 0x150;
} // namespace df
