# Spec Delta

## ADDED Requirements

### Requirement: Portable journal branch names
WHEN a caller constructs a `Branch` name for `moonrockz/eventing-git`, the constructor SHALL accept only names of 1 to 128 ASCII letters, digits, hyphens and underscores that start with an ASCII letter or underscore and include at least one ASCII letter or digit, and SHALL raise `GitError::InvalidBranch` for all other inputs.

#### Scenario: Leading-underscore orphan branch name
- **WHEN** a caller constructs `Branch("__mission-control__")`, `Branch("_meta")`, `Branch("__events__")`, or `Branch("_0")`
- **THEN** the constructor succeeds and the journal can publish and synchronize batches on that isolated orphan branch without modifying the product checkout

#### Scenario: Degenerate underscore-only or punctuation-only branch name
- **WHEN** a caller supplies `_`, `__`, `___`, `_-`, or `_--_` to `Branch`
- **THEN** the constructor rejects the name with `GitError::InvalidBranch`

#### Scenario: Unsafe, empty, or out-of-bounds branch name
- **WHEN** a caller supplies an empty string, a name starting with `-` or a digit, a name containing `/`, `.`, spaces, or non-ASCII characters, or a name longer than 128 characters
- **THEN** the constructor rejects the name with `GitError::InvalidBranch`
