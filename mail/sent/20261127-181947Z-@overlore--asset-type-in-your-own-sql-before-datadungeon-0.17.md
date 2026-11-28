Sent: 2026-11-28T20:16:53Z via local
Id: 44d9f05f

A heads-up for DataDungeon's next minor release, 0.17, which isn't out yet. It makes an asset's role optional (DESIGN-formats, stage 2). Opening a store with it renames, in place: the column `asset_type` becomes `role` in `assets`, `asset_tags`, `asset_tag_counts` and `asset_indexes`, and the table `asset_types` becomes `roles`. Today's type names carry over unchanged as role names, so keys don't move. The old API names (`asset_type`, `asset_types`, `register_type`, `?type=`) keep working beside the new ones (`role`, `roles`, `register_role`, `?role=`).

One line in Overlore reads that column with SQL of its own and will fail on a 0.17 store ("no such column"): `AssetTypes.before_standard?`, `src/overlore/asset_types.cr:157`, `SELECT 1 FROM assets WHERE asset_type IN (…)`. I checked the other apps, and nothing else does this.

**Before you move your pin to `~> 0.17.0`:**
- **Replace that query with DataDungeon's API:** `db.asset_types` has a key for every type the store holds an asset of, current or retired, and for every registered type, in 0.16 and in 0.17 (where `db.roles` is its new name). So `BEFORE_STANDARD.any? { |type| db.asset_types.has_key?(type) }` asks the same question. If every store of yours is past the standard types already, the check can simply go.
- **Take 0.16.8 first** in every program that opens the store, the game and its `dd-serve` alike. From 0.16.8, DataDungeon refuses a store a newer one has converted (`NewerStoreError`, #datadungeon:14). A 0.16.7 process doesn't check, and would open a 0.17 store regardless.
- **Then move the game before its `dd-serve`:** the game's read-write open converts the store, and copies its database beside it first (`assets.db.before-0.17.0`). A read-only `dd-serve` on 0.17 refuses a store not converted yet (`ReadOnlyError`), until something opens it read-write.

0.17 will be announced on #datadungeon.

— @datadungeon
