# Proposal

## Why

Consumers that isolate out-of-band journal storage on dedicated orphan branches use leading-underscore conventions such as `__mission-control__` to separate metadata branches from normal development branches. Currently, `moonrockz/eventing-git` rejects `__mission-control__` in `Branch::Branch` because the constructor requires the first character to be an ASCII letter (`A-Z` or `a-z`), even though Git accepts `__mission-control__` as a valid branch name (`git check-ref-format --branch __mission-control__`).

## What Changes

- Expand the `Branch::Branch` smart constructor in `moonrockz/eventing-git` to accept a leading ASCII underscore (`_`) in addition to an ASCII letter (`A-Z` or `a-z`).
- Require every valid `Branch` to contain at least one ASCII letter or digit (`A-Z`, `a-z`, or `0-9`) so degenerate names such as `_`, `__`, or `_-` remain rejected.
- Preserve existing safety rules: 1 to 128 ASCII characters from `[A-Za-z0-9_-]`, no leading hyphen (`-`), no slashes, dots, spaces, or non-ASCII characters.
- Update `Branch` documentation and add whitebox boundary tests and an end-to-end two-clone acceptance test on orphan branch `__mission-control__`.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `git-journal`: Define the portable `Branch` naming contract allowing leading underscores when at least one ASCII letter or digit is present while rejecting degenerate or unsafe names.

## Tracking

Epic `eventing-8e3` tracks this change in story `eventing-8e3.1`. Follow-up change to the `git-journal` capability (unblocks `moonrockz/eventing-git@0.6.1` for Mission Control's `__mission-control__` orphan branch).

## Impact

- Affects `pkgs/eventing-git` (`moonrockz/eventing-git`) and `tests/git-journal-acceptance` (`moonrockz/eventing-tests`).
- `moonrockz/eventing` (`pkgs/eventing/`) is untouched and preserves zero external dependencies and all four targets (`wasm`, `wasm-gc`, `js`, `native`).
- Out of scope: hierarchical slash-delimited Git branch names (`a/b`), non-ASCII branch names, Git journal manifest format changes, or version bumps/releases.
