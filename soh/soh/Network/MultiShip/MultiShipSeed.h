#ifndef NETWORK_MULTISHIP_SEED_H
#define NETWORK_MULTISHIP_SEED_H
#ifdef ENABLE_MULTISHIP

// MultiShipSeed — the client-side store for the multiworld seed handed out by the
// MultiShip server (F-035 Part B).
//
// The server sends the FULL SeedData over the wire (currently schema v4, which adds the
// shopsanity shop-price table to v3), byte-identical to the .multiship file (see the sibling
// MultiShip repo: src/rando/SeedFile.{h,cpp} + docs/multiship-wire-v3.md). This module
// base64-decodes that blob and deserializes the byte layout (v3 + v4) into a structured,
// mutex-guarded store so the client can:
//   - validate the player's chosen world name before claiming (from the seed-info
//     player list), greying out 'Start Multiworld Save' otherwise,
//   - persist the placements / owners / settings into the QUEST_MULTISHIP save (via
//     SaveManager's "multiship" section) so they survive reloads, and
//   - later (F-040) show the correct item + "belongs to <player>" label at each check.
//
// SCOPE (Part B): receive + persist only. No live cross-world delivery, no game-
// behavior setting application yet.

// C-callable readiness gate. Declared in OTRGlobals.h for the C file-creation code
// (z_sram.c / z_file_choose.c); defined in MultiShipSeed.cpp. Mirrors
// Randomizer_IsSeedGenerated(): true once a full v3 seed has been received or loaded.

#ifdef __cplusplus
#include <cstdint>
#include <mutex>
#include <string>
#include <vector>
#include <set>

namespace MultiShipSeed {

// One routed placement, exactly as the v3 contract carries it. `loc`/`item` are the
// raw RandomizerCheck / RandomizerGet enum values (kept as ints so this header pulls
// in no randomizer enum dependency); `ownerWorld` is the world that receives the item.
struct Placement {
    int loc = 0;
    int locWorld = 0;
    int item = 0;
    int ownerWorld = 0;
};

// One curated setting: RandomizerSettingKey enum value -> base SoH option index.
struct Setting {
    int key = 0;
    int value = 0;
};

// One shuffled shop slot's price (F-046 Pass 3 shopsanity). `check` is a RandomizerCheck
// enum value; `price` the rupee cost. Prices are per-check (world-agnostic); applied to the
// Context via ItemLocation::SetCustomPrice so the slot shows + charges the generated cost.
struct ShopPrice {
    int check = 0;
    int price = 0;
};

// One gossip-stone hint (F-053, seed schema v5). The engine classifies + assigns; this client
// rebuilds a Rando::Hint from it (see MultiShip_BuildGossipHints) and the unchanged gossip-stone
// display path renders it. Only the fields relevant to `type` are meaningful. `type` values match
// the engine's SeedFile::GossipHintType: 0 junk, 1 WOTH, 2 foolish, 3 item, 4 item->area, 5 trial.
struct GossipHint {
    int stoneWorld = 0;  // which world's gossip-stone set this hint is on
    int stone = 0;       // RandomizerCheck of the RC_*_GOSSIP_STONE
    int type = 0;        // GossipHintType
    int area = 0;        // RandomizerCheckArea (WOTH / foolish / item->area target area)
    int check = 0;       // RandomizerCheck (item hint's location)
    int item = 0;        // RandomizerGet (item / item->area hint)
    int world = 0;       // world the area/location is in (owner-label reference)
    int itemWorld = 0;   // world that owns `item`
    int arg = 0;         // junk text index (0..70) / required trial count
};

// The deserialized v3 seed + this client's place in it. A copy is returned by
// Snapshot() (for saving) and pushed by LoadFromSnapshot() (on load).
struct Data {
    bool ready = false;        // a full v3 seed has been received or loaded
    int worldId = -1;          // this client's assigned world (index into players)
    uint64_t seed = 0;         // numeric RNG seed
    std::string seedId;        // human-readable id
    std::vector<std::string> players;
    std::vector<Placement> placements;
    std::vector<Setting> settings;
    std::vector<ShopPrice> shopPrices;  // shuffled shop slot prices (shopsanity; empty if off)
    std::vector<GossipHint> gossipHints; // per-gossip-stone hints (F-053; empty if No Hints)
};

// --- Seed-info (non-locking) — learned from the server's multiworld_seed_info push.
// Used only to validate the chosen name before claiming a world.
void SetKnownPlayers(const std::string& seedId, const std::vector<std::string>& players);
std::vector<std::string> GetKnownPlayers();
// True if `name` is one of the seed's world names (case-sensitive exact match).
bool IsNameValid(const std::string& name);

// --- Full seed (granted) -----------------------------------------------------------
// Decode base64 -> parse the seed byte layout (v3 or v4) -> populate the store + mark ready.
// Returns false (and fills `err`) on malformed input; the store is left unchanged on failure.
// `worldId` is the server-assigned world index from the multiworld_seed envelope.
bool DeserializeSeedFromBase64(const std::string& base64, int worldId, std::string& err);

// True once a full seed is present (received this session or loaded from a save).
bool IsReady();

// Thread-safe copy of the full store (for SaveManager serialization / inspection).
Data Snapshot();
// Replace the store from a loaded save (SaveManager "multiship" section) and mark ready.
void LoadFromSnapshot(const Data& data);
// Forget everything (e.g. leaving a multiworld file). Leaves knownPlayers intact only
// if still connected — callers decide; this clears the full-seed half.
void Clear();

// --- Collected checks (F-040) ------------------------------------------------------
// The set of RandomizerCheck ids (ints) we've already collected in our own world. This
// is the idempotency guard so a check grants/reports exactly once across reloads and
// reconnects. Persisted in the SaveManager "multiship" section alongside the seed.
// Thread-safe (the main-thread item pipeline writes it; SaveManager reads it).
void MarkCollected(int check);
bool IsCollected(int check);
std::vector<int> GetCollected();
void SetCollected(const std::vector<int>& checks);
void ClearCollected();

// --- Start-state applied marker (F-044) --------------------------------------------
// One-time guard so the save-init starting grants (adult age + Master Sword, full
// wallets, Skip Child Zelda letter/flags, completed masks) are applied exactly once
// across reloads — the same role RC_LINKS_POCKET plays for the F-041 reward, but for
// the whole start-state block. Persisted in the SaveManager "multiship" section.
void SetStartStateApplied(bool applied);
bool IsStartStateApplied();

// --- Request lifecycle status (for the 'Start Multiworld Save' menu) ---------------
// A short human-readable line describing the last request outcome ("Requesting…",
// "Seed received (world 1: Player 1)", "Denied: unknown_name", …). Thread-safe.
void SetStatus(const std::string& status);
std::string GetStatus();

} // namespace MultiShipSeed
#endif // __cplusplus

#endif // ENABLE_MULTISHIP
#endif // NETWORK_MULTISHIP_SEED_H
