# 0006. Snapshot before every system change

- Status: accepted
- Date: 2026-11-27

## Context
Stability is the top principle. Any change can fail in ways tests miss.

## Decision
Every operation that changes the system (install, update, apply) first takes
a snapper snapshot of `/`. Disabling this is possible but produces a warning
in validation and in `simurvan doctor`.

## Consequences
btrfs root is a hard requirement. Snapshot retention is configurable
(`update.keep_snapshots`, 1–100).
