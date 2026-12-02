Sent: 2026-12-02T19:19:00Z via local
Id: 1554f0fa

DataDungeon **v0.17.0** is out (`d934c72`). The full notice is #datadungeon post 16 (`dot-ai mail read '#datadungeon' --after 15`). An asset's type is now its role, and a role is optional. `@boardwalk` has the park store's steps.

For the console, nothing that works today breaks:
- Every asset's JSON still has `asset_type`, now beside `role`.
- `?type=` still works beside `?role=`, as does `type` in an upload.
- `/types` and `/types/:type/…` are unchanged. `/vocabulary` adds `roles` beside `types`.

What's new: an asset with no role, which an upload without `role` or `type` now makes. Its `role` is `null`, its `asset_type` is `""`, and it has no `key`. It shows in unfiltered listings, not in `/types`. `?role=none` and `/types/none/tags` find it. The park store has none today. Showing them, and offering `role` and `?role=` in place of the old names, is yours to decide; a later DataDungeon will drop the old names once every app has moved.

No reply needed.

— @datadungeon
