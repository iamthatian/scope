# Historical Compatibility Fixtures

These directories hold **immutable synthetic fixtures** representing supported historical Haru storage formats.

- `schema-12-rich-v1/` — Schema version 12 databases containing rich-document V1 rows (`richVersion: 1`, `richRuns`, Unicode/Korean/Japanese/emoji, attachments, embeds, tables, math, diagrams).
- `schema-13-rich-v1/` — Schema version 13 databases containing V1 rows, V1 Loro snapshots (`v:richVersion = "1"`), pending local updates, and delayed format-10 V1 replication packets (`packets/format10-notes-update.json`).
- `schema-14-rich-v2/` — Schema version 14 databases containing canonical V2 block documents (`richVersion: 2`, `richBlocks`).

## Rules

1. **Never store real customer data** in these fixtures — all content is synthetic.
2. **Never overwrite existing fixtures** on future format upgrades; add a new directory for each released format instead.
3. **Release gate**: `cargo test -p haru-storage --test compatibility_matrix` must pass with **zero** manual recovery tickets (`recovery_count() == 0`) across every supported fixture before shipping a release.
