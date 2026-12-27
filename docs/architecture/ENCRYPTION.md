# Encryption and migration in Haru

This branch changes the sync zone and introduces a new encrypted format. Keep it in development until the signed-device checks below pass. Deploying a CloudKit schema or distributing a build is a separate release decision.

## Key ownership

Each installation generates a separate secret for each app. Its recovery code is sensitive and can unlock local snapshots and exported encrypted archives from that installation. SQLCipher still uses the existing HKDF-derived database key. A separate device-only Keychain item protects the shared Notes and Tasks backlink database. Journal content never goes into that index.

The first successful creator of a library manifest becomes the sync owner. Keep that installation's recovery code separately from backups. The owner can grant access, recover the current keyring and sign changes. A recipient's own recovery code cannot replace the owner code. Recovery requires a valid copy of the manifest or a separately exported backup. Anyone with the owner's recovery code can recover ownership. A lost owner credential needs a new trust root and a new library. Removing a recipient does not revoke the owner.

The owner publishes a bootstrap key through iCloud Keychain. It authenticates access to the outer manifest envelope and grants access to epoch one. Later sync keys are random and distributed to authorized recipients through CryptoKit X-Wing HPKE, with a separate owner recovery copy. The outer manifest still needs the bootstrap key. After rotation, an Apple device without X-Wing support cannot enroll as a recipient. Before rotating, verify that every remaining recipient supports iOS or macOS 26 or later and enroll it explicitly.

The signed manifest binds the account, domain, library ID, owner public key, recipients, encrypted keyring and policy. The first accepted manifest establishes trust. A device stores its highest accepted generation, policy, owner, library ID and signed-body digest in local Keychain. This rejects older generations and same-generation forks on that installation. A fresh installation without that pin depends on CloudKit and the bootstrap credential for first use. There is no global rollback witness.

## Data flow

Rust owns v3 serialization, authenticated opening and sealing, reader and writer gates, and owner policy transitions. Swift owns Keychain operations, signing, HPKE, the CloudKit transaction loop and migration checkpoints. The format is independent of the Loro packet version and the SQLCipher schema. The only enabled suite is AES-256-GCM. Adding a suite requires a distinct identifier, test vectors and an explicit policy change.

The fixed header contains the ASCII magic HARU-SEALED-3, suite byte, domain byte, purpose byte, big-endian 64-bit epoch, 32-byte library ID and 32-byte wrapping-key digest. It is followed by a wrapped random 32-byte data key and sealed content. Both use 12-byte random nonces and full 16-byte tags. The key wrap authenticates the header and object name. Content also authenticates the wrapped key. Names are immutable packet identifiers or logical archive identifiers. Epoch routing is provisional until authentication succeeds.

The private HaruSecureV3 zone uses UpdateBatch records. The security-v3 record holds the sealed signed manifest. Data writes atomically include its fetched record change tag. A stale writer must reload policy. One packet is sent per transaction. Monitor CloudKit request rates on large libraries. CKSyncEngine handles fetching and push notifications. The encrypted Rust outbox survives a failed send. The old engine cursor is ignored on switching zones.

## Operator sequence

1. Export encrypted snapshots on each device and retain the matching recovery codes. Check a restore on a separate, empty, unbound library. A portable backup contains logical items, collections and media. It does not clone the CRDT replica, history or credentials. JSON exports remain readable.
2. Bring old devices online. During initial migration, Haru reads the private HaruData zone and verifies packets as it imports them. Migration checkpoints are locally encrypted. Migration may require the original sender's key. An older client can still write to its old zone. Old-zone imports depend on that zone's integrity, including its historical plaintext records.
3. Open Settings → iCloud → Sync security. Check the owner and authorize each additional device using its public enrollment key. Compare the fingerprint on both devices through a trusted channel.
4. Rotate to end automatic enrollment. Revocation removes the selected recipient and rotates the sync epoch. This cannot erase already downloaded data, previous ciphertext or secrets copied off a device.
5. Use Recover older iCloud edits for outstanding legacy packets. Re-encrypt and verify cloud history resumes from a checkpoint. A separate scan from the beginning checks the active epoch before retiring old keys. Each manifest change starts a new checkpoint scope.
6. Close legacy sync only after every device has upgraded and late edits are reconciled. The app verifies copies and removes matching old records. CloudKit cannot atomically delete from one zone while updating another. Older clients can still recreate records in their own namespace. Keep those clients offline after closure. Recovery of subsequent old-zone edits requires a separate manual export.

Do not roll back by installing a legacy client over a migrated library. Preserve the current database and outbox. Retry from the latest checkpoint with a compatible client. If an owner code is unavailable, preserve all working installations before attempting recovery.

## Local files

New share drafts use a separate capture-group Keychain key. Old text drafts remain readable until reviewed or discarded. Quick Look and recording require temporary clear files. Haru uses private directories with process leases, iOS file protection and cleanup of abandoned directories at the next launch. OS-level copies, external exports and previously retained pre-App-Group databases are outside this mechanism.

## Verification before distribution

- Run cargo test --workspace --locked --offline, scripts/check-security.sh and scripts/replicas.sh. Keep the fixed v1, v2 and v3 vectors. Add vectors before changing a shipped suite.
- Build the three macOS apps and check all three iOS targets. Verify signed Keychain access from each share extension and both backlink index owners.
- Run Live Haru and Paired Haru with isolated development zones. They exercise v3 upload, asset retrieval and replay. They must never import the real legacy zone.
- In separate disposable development containers test concurrent first creation, stale change tags, delayed Keychain delivery, interruption after each migration page, offline edits across multiple rotations, account changes, restoration from an older snapshot and retirement with a late legacy writer.
- Verify independent security review, real-device performance, quota behavior and recovery before enabling deployment. This design does not claim comprehensive post-quantum security. Manifest signatures use Ed25519 and bootstrap still depends on Apple's services.
