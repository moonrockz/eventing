# Design

## Context

`moonrockz/eventing-git` models the target remote branch with a dedicated domain type `Branch` whose private `value : String` field can only be constructed through `Branch::Branch(text : String) -> Branch raise GitError`. Previously, `Branch::Branch` required `text[0]` to be an ASCII letter, blocking out-of-band orphan branch names such as `__mission-control__`. See [proposal.md](proposal.md).

## Goals / Non-Goals

**Goals:**
- Accept leading-underscore portable branch names such as `__mission-control__`, `_meta`, `__events__`, and `_0`.
- Reject degenerate names with no alphanumeric characters (`_`, `__`, `_-`) while keeping all prior safety guards intact.
- Verify end-to-end publication and synchronization on `__mission-control__` against a real temporary Git repository.

**Non-Goals:**
- Supporting slash-separated branch hierarchies (`refs/heads/a/b`), dots, spaces, or non-ASCII ref names.
- Changing the `Branch` public type signature, manifest format version, or `refs/eventing/journals/<sha256>` local ref scheme.

## Decisions

### GIT-2. Permit leading underscores when an alphanumeric character is present (Call)

Keep `Branch` as a single-field private struct parsed once at construction time (`Branch::Branch`). Update the character checks to:

1. Length between 1 and 128 inclusive (`text.length() >= 1 && text.length() <= 128`).
2. First character in `'a'..'z' | 'A'..'Z' | '_'` (still rejecting leading `'-'` to prevent Git CLI option injection and leading digits to keep names readable and portable).
3. Every character in `'a'..'z' | 'A'..'Z' | '0'..'9' | '-' | '_'` (excluding `/`, `.`, whitespace, control characters, and non-ASCII).
4. At least one character in `'a'..'z' | 'A'..'Z' | '0'..'9'` (`text.iter().any(...)`), rejecting degenerate names like `_`, `__`, or `_-`.

On failure, raise `GitError::InvalidBranch(text)` with the rejected input. All downstream Git plumbing (`refs/heads/<branch>`, `manifest.branch`, archive source identity, and SHA-256 local ref hashing) already operates safely on this character set, and `git check-ref-format --branch __mission-control__` accepts it natively.

Alternatives considered:
- Allowing arbitrary `git check-ref-format` names: rejected because slashes, dots, and leading hyphens broaden path and CLI-argument edge cases across platforms.
- Allowing underscore-only names like `_` or `__`: rejected as degenerate and confusing in ref listings.

## Risks / Trade-offs

| Risk | Mitigation |
| --- | --- |
| Degenerate underscore-only names (`_`, `__`) accepted by a naive leading-character relaxation | Require at least one ASCII letter or digit (`[A-Za-z0-9]`) and test both sides of the boundary in `git_wbtest.mbt`. |
| Git CLI option injection or invalid ref format on new names | Keep leading `-`, `/`, `.`, whitespace, and non-ASCII rejected, and verify `__mission-control__` with `git check-ref-format --branch` and two-clone sync in `tests/git-journal-acceptance`. |
