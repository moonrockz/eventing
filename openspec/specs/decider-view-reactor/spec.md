# decider-view-reactor Specification

## Purpose

Defines the pure functional `Decider`, `View`, and `Reactor` primitives and their composition combinators for modeling commands, state transitions, read-side folds, and event-driven reactions without I/O.

## Requirements

### Requirement: Pure value-first Decider primitive
The system SHALL provide a value-first `Decider[C, S, E, R]` composed of `initial : S`, `decide : (C, S) -> Result[ReadOnlyArray[E], R]`, `evolve : (S, E) -> S`, and `is_terminal : (S) -> Bool` that performs no I/O and returns immutable event sequences.

#### Scenario: Decider accepts a command and emits events
- **WHEN** `decide(command, state)` evaluates a valid business command against the current state
- **THEN** it returns `Ok(events)` as an immutable `ReadOnlyArray[E]` and leaves the input state unchanged

#### Scenario: Decider rejects an invalid command with a domain rejection
- **WHEN** `decide(command, state)` violates a domain invariant
- **THEN** it returns `Err(rejection)` with the typed domain rejection `R` and produces no events

#### Scenario: Decider reports terminal state
- **WHEN** `is_terminal(state)` is evaluated on a state
- **THEN** it returns `true` for states where the lifecycle has ended and `false` otherwise

### Requirement: Accepted idempotent no-op outcome
When a `Decider` accepts a command that requires no state change, `decide` SHALL return `Ok([])` as a distinct accepted idempotent no-op outcome rather than a rejection.

#### Scenario: Idempotent command produces empty event list
- **WHEN** a command representing an already-satisfied state transition is decided
- **THEN** `decide` returns `Ok([])` with length `0` and folding those events leaves the state equal to the prior state

### Requirement: Deterministic Decider folding and decision from history
The system SHALL provide `fold` and `decide_from` operations on `Decider[C, S, E, R]` that fold events left-to-right from `initial` using `evolve` and evaluate a command against the resulting state.

#### Scenario: Folding an empty event history returns initial state
- **WHEN** `decider.fold([])` is evaluated
- **THEN** the result equals `decider.initial`

#### Scenario: Folding concatenated histories is associative
- **WHEN** `decider.fold(xs + ys)` is compared with folding `ys` from `decider.fold(xs)`
- **THEN** both produce identical states

#### Scenario: Deciding from history evaluates against folded state
- **WHEN** `decider.decide_from(history, command)` is called
- **THEN** it returns the exact same `Result[ReadOnlyArray[E], R]` as `decider.decide(command, decider.fold(history))`

### Requirement: Decider mapping and combination combinators
The system SHALL provide `map_command`, `map_event`, `map_rejection`, and `combine` combinators on `Decider` that transform or compose deciders while preserving purity, terminal checks, and functor laws.

#### Scenario: Mapping with identity preserves Decider behavior
- **WHEN** `map_command`, `map_event`, or `map_rejection` is applied with identity functions
- **THEN** the transformed `Decider` produces the exact same folded states and decision results as the original

#### Scenario: Combining two Deciders routes commands and evolves product state
- **WHEN** two deciders `d1` and `d2` are composed with `combine`
- **THEN** a command targeted to `d1` decides only against `d1`'s state slice, emits events tagged for `d1`, leaves `d2`'s state slice unchanged, and `is_terminal` holds only when both slices are terminal

### Requirement: Pure View primitive and combination
The system SHALL provide a pure `View[S, E]` composed of `initial : S` and `evolve : (S, E) -> S`, together with `fold` and `combine` operations for building read-side state without commands or side effects.

#### Scenario: View folds events deterministically
- **WHEN** `view.fold(events)` runs over an ordered sequence of events
- **THEN** it starts from `view.initial` and applies `view.evolve` strictly in event order

#### Scenario: Combining two Views folds both read models in one pass
- **WHEN** two views `v1` and `v2` are composed with `combine` and folded over a sequence of events
- **THEN** the combined product state equals `(v1.fold(events), v2.fold(events))`

### Requirement: Pure Reactor primitive
The system SHALL provide a pure `Reactor[E, C]` defined by `react : (E) -> ReadOnlyArray[C]` (along with `combine`, `map_event`, and `map_command`) that derives zero or more follow-up commands from an observed event without performing I/O or mutating streams.

#### Scenario: Reactor emits zero or more follow-up commands for an event
- **WHEN** `reactor.react(event)` evaluates a domain event
- **THEN** it returns an immutable `ReadOnlyArray[C]` containing all follow-up commands triggered by that event, or an empty array when no reaction applies

#### Scenario: Combining two Reactors concatenates emitted commands
- **WHEN** two reactors `r1` and `r2` are composed with `combine`
- **THEN** reacting to an event returns all commands from `r1` followed by all commands from `r2`
