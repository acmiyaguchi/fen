# Machine language reference

This page describes the sequential machine language that `defmachine` accepts today, and walks through one runnable machine.
It describes shipped behavior only, using the [elaborator](../packages/util/src/fen/util/machine/ir.fnl), the [Fennel emitter](../packages/util/src/fen/util/machine/fennel.fnl), the [macros](../packages/util/src/fen/util/machine/macros.fnl) and the [Quint adapter](../packages/util/src/fen/util/machine/quint.fnl) as ground truth.
The language is a test-only pilot: no production module uses it (see the [pilot report](executable-machines.md)).
The [theory note](machine-theory.md) states the semantics more formally, and the [roadmap](machine-roadmap.md) lists open work.

## Tutorial: a capped counter

The tutorial machine lives in [`spec/machines/tutorial/`](../spec/machines/tutorial/machine.fnl).
It counts up to a limit, then stops until it is reset.
[`tutorial_test.fnl`](../spec/machines/tutorial/tutorial_test.fnl) asserts every observation and diagnostic quoted below.

```fennel
(import-macros {: defmachine} :fen.util.machine.macros)

(defmachine capped-counter
  (state {:count int
          :limit int
          :mode (enum :counting :stopped)
          :note (option str)})
  (input :add {:by int})
  (input :stop {:why (option str)})
  (input :reset {})
  (init [limit int] (requires (> limit 0))
        {:count 0 :limit limit :mode :counting})
  (defn room [count int limit int] (- limit count))
  (action add-below :add
          (and (= state.mode :counting) (> input.by 0)
               (< input.by (room state.count state.limit)))
          {:count (+ state.count input.by)})
  (action add-to-limit :add
          (and (= state.mode :counting) (> input.by 0)
               (>= input.by (room state.count state.limit)))
          {:count state.limit :mode :stopped :note "limit"})
  (action stop :stop (= state.mode :counting) {:mode :stopped :note input.why})
  (action reset :reset (= state.mode :stopped)
          {:count 0 :mode :counting :note nil})
  (invariant count-in-range
             (and (>= state.count 0) (<= state.count state.limit)))
  (invariant counting-below-limit
             (or (= state.mode :stopped) (< state.count state.limit)))
  (invariant note-only-when-stopped
             (or (not (some? state.note)) (= state.mode :stopped))))
```

Run it with the fast suite; no model checker is needed.

```sh
make test TESTS=spec/machines/tutorial
```

### Initialize

`(require :spec.machines.tutorial.machine)` returns `{: name : initial : step : enabled : actions}`.
`(m.initial 3)` returns `{:count 0 :limit 3 :mode :counting}`.
The optional `note` is omitted from `init`, so it starts absent (`nil`).
`(m.initial 0)` fails the `requires` form and raises `capped-counter: init requirement 1 failed`.

### A boundary update

From `{:count 1 :limit 3 ...}`, an `:add` of 2 exactly fills the remaining room.
`add-below` needs `by < room`, so only `add-to-limit` is enabled, and the successor is `{:count 3 :limit 3 :mode :stopped :note "limit"}`.
An `:add` of 4 from zero also takes `add-to-limit`, which clamps `count` to the limit instead of adding.
The pair of guards splits the `by` axis at the room: `<` on one side, `>=` on the other.

### A disabled input

`{:type :add :by 0}` matches no guard, because both add actions need `by > 0`.
`(m.enabled s {:type :add :by 0})` returns `[]`, and `(m.step s {:type :add :by 0})` raises an error ending in `capped-counter: no action accepts input add`.
The caller's state table is unchanged.
Once stopped, `:add` and `:stop` are both disabled and `enabled` returns `[:reset]` for a reset.
A disabled input is not a transition: there is no "ignore" action unless the machine declares one.

### Omitted fields and optional values

`stop` writes only `mode` and `note`, so `count` and `limit` are copied from the pre-state.
`{:type :stop :why "manual"}` stores `"manual"`, and `{:type :stop}` leaves `note` absent because the optional input field is absent.
`reset` writes `:note nil` to clear the note.
Without that entry, the old note would be preserved, which the third [mutant](../spec/machines/tutorial/mutants.tsv) shows: the model reports `inv_note_only_when_stopped` violated.

### Overlapping guards and determinism

The first mutant changes `add-below` to `(<= input.by (room state.count state.limit))`.
Now both add actions accept the exact remaining room.
On `(overlap.initial 2)` with `{:type :add :by 2}`, `enabled` returns `[:add-below :add-to-limit]`.
`step` silently takes the first match and returns `{:count 2 :limit 2 :mode :counting}`, a counting machine at its limit.

First-match dispatch makes `step` a function, but it does not make the machine deterministic.
It resolves the overlap by declaration order without reporting it, so reordering two actions can change behavior with no diagnostic.
Overlap is visible in two places only:

- `enabled` lists every accepting action, so a test can assert at most one name.
- The generated model checks `deterministic`: for every input in the check domain, at most one action is enabled.
  `make check-machines` reports this mutant as `deterministic violated`.

Neither check runs inside `step`.
The determinism check also permits zero matches, so it proves neither totality nor progress.

### Rejected forms

Each edit below is rejected before the macro expands, with the file and line of the statement and an exact message.
The test asserts the message for both the standalone elaborator and `require`.

| Edit to `machine.fnl` | Diagnostic |
| --- | --- |
| `stop` sets `:mode :paused` | `spec/machines/tutorial/machine.fnl:28: field mode expects (enum :counting :stopped), got "paused"` |
| `reset` tests `(= state.mode :stoped)` | `spec/machines/tutorial/machine.fnl:29: "stoped" is not one of (enum :counting :stopped)` |
| `room` uses `(* limit count)` | `spec/machines/tutorial/machine.fnl:19: operation * is not allowed in a machine expression` |
| `init` omits `:limit` | `spec/machines/tutorial/machine.fnl:17: init must set field limit` |

Through `require`, Fennel wraps the diagnostic with the position of the `defmachine` form, for example `spec/machines/tutorial/machine.fnl:9:0: Compile error: spec/machines/tutorial/machine.fnl:28: field mode expects ...`.
Line numbers follow the checked-in source; the test derives them from the file, so the messages are exact for the current layout.

### Check the model

```sh
nix develop -c make check-machines MACHINES=spec/machines/tutorial
```

This generates a Quint model from the machine and [`domain.fnl`](../spec/machines/tutorial/domain.fnl), simulates it, proves the invariants with Apalache and runs the three mutants.
Expected output ends with:

```text
ok   spec/machines/tutorial: Apalache obligations of the generated model
ok   spec/machines/tutorial: mutant 1 (add-below also accepts the exact remaining room, overlapping add-to-limit) -> deterministic violated
ok   spec/machines/tutorial: mutant 2 (add-to-limit overshoots instead of clamping to the limit) -> inv_count_in_range violated
ok   spec/machines/tutorial: mutant 3 (reset omits the note, so the old note is preserved) -> inv_note_only_when_stopped violated
machines: 0 failed
```

Model results hold for the generated model within the domain: limits 1–3, counts 0–3, adds 0–4 and one free stop reason.
They are not observations of the compiled Lua, and they do not cover integers outside that domain.

## Language reference

### The machine form

A machine module imports the macro and ends with one `defmachine` form:

```fennel
(import-macros {: defmachine} :fen.util.machine.macros)
(defmachine name statement ...)
```

The form expands to a table `{: name : initial : step : enabled : actions}`, so the module's value is the machine.
The compiled code requires nothing at run time.
`(machine-ir name statement ...)` from the same macro module expands to the normalized IR as a data literal, for tests that compare views of a machine.
[`scripts/machines/check.fnl`](../scripts/machines/check.fnl) and [`gen.fnl`](../scripts/machines/gen.fnl) parse `machine.fnl` without compiling it and reject a file with more than one `defmachine` form.

### Statements

Statements may appear in any order, with one exception: a helper may call only helpers declared above it.

| Statement | Form | Rules |
| --- | --- | --- |
| `state` | `(state {:field type ...})` | Exactly one. Field names are keywords; `type` is reserved. |
| `input` | `(input :kind {:field type ...})` | One per input kind; every action names one. The kind is a keyword and unique. The field table may be omitted for an input with no fields. A field name used by several inputs must have the same type in each. `type` is reserved. |
| `init` | `(init [param type ...] (requires expr) ... {record})` | Exactly one. Zero or more `requires` forms come before the record. |
| `defn` | `(defn name [param type ...] expr)` | A pure helper with one expression body. Its result type is inferred. |
| `action` | `(action name :kind guard {record})` | At least one. The guard must be `bool`. The record is the update. |
| `invariant` | `(invariant name expr)` | Optional. A `bool` expression over `state` and helpers. |

Helper, action and invariant names share one namespace and must be unique.
Parameters and state fields are separate namespaces.
Any other statement head is rejected with `unknown machine statement <head>`.

### Types

| Type | Values | Notes |
| --- | --- | --- |
| `int` | Lua integers | Literals must be integers; `1.5` is rejected. |
| `bool` | `true`, `false` | |
| `str` | Lua strings | Compared with `=` and `not=` only. |
| `(enum :a :b ...)` | the listed keywords, as strings | Values are deduplicated and sorted. |
| `(option T)` | absent or a `T` | `T` may not be an option. |

A keyword literal such as `:idle` has its own singleton type.
It may be stored in an enum that lists it or in a `str`.
An enum value may be stored in a wider enum or a `str`, but a `str` may not be stored in an enum.
Comparing an enum (or an option of one) with a literal it does not list is rejected, because it can never be equal.
Comparing a `str` with any literal is accepted.

### Expressions

Guards, updates, `requires`, helper bodies and invariants use the same closed set of forms.

| Form | Meaning |
| --- | --- |
| integer, boolean or keyword literal | a constant |
| `nil` | the absent value, for an option |
| `state.f` | a field of the pre-state; actions and invariants only |
| `input.f` | a field of the input; actions only, and only fields of the action's kind |
| a parameter name | an `init` or helper parameter, in that form only |
| `(and a b ...)`, `(or a b ...)` | two or more `bool` operands |
| `(not a)` | one `bool` operand |
| `(= a b)`, `(not= a b)` | two operands of related types |
| `(< a b)`, `(<= a b)`, `(> a b)`, `(>= a b)` | two `int` operands |
| `(+ a b)`, `(- a b)` | exactly two `int` operands |
| `(if c1 v1 c2 v2 ... else)` | conditions with values and a mandatory final else |
| `(default opt value)` | the option's payload, or `value` when absent |
| `(some? opt)` | whether the option is present |
| `(helper arg ...)` | a `defn` helper call with the declared number of arguments |

Anything else is rejected, including `fn`, `let`, `do`, `set`, `tset`, `.`, `*`, `/`, `%`, unary `-`, table and sequence expressions, global functions and calls to other macros.
Validation happens before expansion, so a nested macro never runs.
The input tag is not readable: `input.type` is rejected because `type` is not a declared field.

### Optional values

An option is absent (`nil` in Lua, `None` in the model) or present.
`false` is a present value of `(option bool)`: `(some? x)` is true for it and `(default x true)` returns `false`.
A non-option value is coerced into an option where one is expected, so `{:note "limit"}` stores a present string and `(= state.note "limit")` compares with a present value.
`nil` is the only way to write absent, and it is accepted only where an option is expected.
Comparing a non-option field with `nil`, such as `(= state.count nil)`, still elaborates because the comparison widens to an option, but it is always false.
Ordering comparisons and arithmetic reject options; unwrap them with `default` first.
`if` branches of an option type and a payload type join to the option type.

### Initialization

`init` declares typed parameters, `requires` conditions over those parameters and helpers, and a record for the initial state.
The record must set every non-option state field.
An omitted option field starts absent.
`init` cannot read `state` or `input`.
A machine with no parameters, `(init [] ...)`, compiles and runs, but its generated Quint model does not typecheck: Quint rejects the zero-argument `initOk()` and `initial()` calls with `QNT000`.
Until the adapter handles that case, give a machine you model-check at least one parameter, with a one-value domain if it needs none, as the tutorial's `limit` does.
`initial` checks each `requires` form in order with `assert` and raises `<name>: init requirement <k> failed` for the first false one.
It does not check parameter types.

### Valid inputs

An input is a table whose `type` field names a declared input kind.
It is valid when every field its kind declares holds a value of the declared type, where an option field may be `nil`.
Fields the kind does not declare are ignored.
The compiled code does not validate inputs: an unknown `type` is a disabled input, but a missing or mistyped field is the caller's error.
For example, `{:type :add}` raises a Lua comparison error, and `{:type :add :by 1.5}` is accepted and stores `1.5` in an `int` field.
The same applies to states passed to `step` and `enabled`: pass a state produced by `initial` or `step`, or one that matches the declared types.

### Guards and dispatch

An action is enabled for a state and input when the input's `type` equals the action's kind and its guard is true.
`(m.enabled state input)` returns the names of every enabled action in declaration order.
`(m.step state input)` evaluates guards in declaration order and applies the first enabled action.
When none is enabled, `step` raises `<name>: no action accepts input <type>`, prefixed by Lua's position for the generated code.
Guards are evaluated with Lua's short-circuiting `and`, and a guard is evaluated only for its own input kind.
`step` stops at the first match while `enabled` evaluates every guard of the kind, so an invalid input can raise in one and not the other.
First-match order is not a determinism argument; see [the tutorial](#overlapping-guards-and-determinism).

### Updates

An update record names the fields an action changes.
Every right-hand side reads the pre-state, so `{:x state.y :y state.x}` swaps two fields.
Fields the record omits are copied from the pre-state, including absent options.
An empty record `{}` copies every field.
An update may not name an undeclared field, and each value must fit its field's type.

### Caller-owned data

`step` returns a fresh table holding exactly the declared state fields, even when the update is empty.
It never mutates its state or input argument and keeps no reference to either.
Undeclared fields on the caller's state are not carried into the successor.
All declared values are scalars, so the successor shares no mutable data with its arguments.
`enabled` returns a fresh list.
The caller owns storage, sequencing, input validity and any I/O that follows a transition.

### Invariants

Invariants are specification only.
They are type-checked at elaboration, then emitted into the generated Quint model and never into the compiled step.
A Lua state that violates an invariant is not detected at run time.

## What happens where

| Stage | When | What it catches | How it reports |
| --- | --- | --- | --- |
| Elaboration | macro expansion (`require`, `/reload`) or the standalone parse in `check.fnl` and `gen.fnl` | forms outside the language, type errors, unknown names, missing or duplicate declarations, missing init fields | `<file>:<line>: <message>`, before any code runs |
| Model generation | `check-machines`, `gen.fnl`, or tests that call `quint.model` | missing domain entries, names that do not translate to Quint, unsupported string characters | an error naming the field or name |
| Run time | `initial`, `step`, `enabled` | a false `requires`, a disabled input | a raised error; `enabled` returns `[]` |
| Model checking | `check-machines` | invariant violations, overlapping guards (`deterministic`), non-inductive invariants | Quint and Apalache results within the domain |

The `<line>` of an elaboration diagnostic is that of the innermost list or symbol around the problem.
Literals carry no position, so an error about one reports the innermost list around it, such as the comparison it appears in.
A literal or type error directly inside a record has no such list, so it reports the enclosing statement's line.
Errors about the whole machine, such as `missing init` or conflicting input field types, report the line of the machine name.

Common elaboration messages, with `<...>` for the specific names:

- `operation <op> is not allowed in a machine expression`
- `unknown name <name>`, `undeclared state field <f>`, `input <kind> has no field <f>`
- `state is not available here`, `input is not available here`
- `field <f> expects <type>, got <type>`, `<op> expects <type>, got <type>`, `cannot compare <type> with <type>`
- `"<literal>" is not one of (enum ...)`
- `only integers are supported`
- `if needs condition/value pairs and a final else`, `<op> takes two operands`, `and needs at least two operands`
- `action <name> uses undeclared input <kind>`, `update sets undeclared field <f>`
- `init must set field <f>`, `missing state declaration`, `missing init`, `a machine needs an action`
- `duplicate name <name>`, `duplicate input <kind>`, `duplicate init`, `duplicate state declaration`
- `input field <f> has different types in different inputs`, `nested options are not supported`

[`ir_test.fnl`](../packages/util/tests/machine/ir_test.fnl) covers the library's rejections.

## Numbers and check domains

The compiled step uses Lua 5.4 integer arithmetic, which wraps on overflow: `math.maxinteger + 1` is `math.mininteger`.
Quint's `int`, and Apalache's encoding of it, are unbounded mathematical integers.
The two agree only while values stay in range, and no check today enforces that range at run time.
Floats are rejected as literals but not as input or parameter values (see [valid inputs](#valid-inputs)).

The generated model is checked over a finite domain from `domain.fnl`:

| Key | Shape | Required for |
| --- | --- | --- |
| `:params` | `{name [values]}` | every `init` parameter; an option parameter also gets absent |
| `:state` | `{field [lo hi]}` or `{field ["strings"]}` | every `int` state field, including options; a `str` field ranges over its listed strings plus the literals the machine stores in it, so its entry is needed only for values that come from inputs or parameters |
| `:input` | `{field [lo hi]}` or `{field ["strings"]}` | every `int` and `str` input field, including options of them |
| `:steps` | integer, default 10 | the simulation and bounded-check depth |

`bool` and enum fields need no entry.
The model's `INPUTS` is every combination of input field values in the domain, and `STATES` is every combination of state field values.
Simulation and the bounded check start from every initial parameter choice and apply inputs from `INPUTS`; state values may leave `STATES` there without failing.
The inductive check also requires every successor of a state in `STATES` that satisfies the invariants to stay in `STATES`.
So an integer field needs an invariant that bounds it, as `count-in-range` does for `count`.

## Unsupported

These are not part of the language today:

- multiplication, division, modulo, unary minus, bit operations and string operations other than equality;
- ordering comparisons on strings, enums, booleans or options;
- records, sequences, maps, sets or nested options as values;
- local bindings, recursion, loops and higher-order functions;
- reading the input tag in a guard, or reading another input kind's fields;
- explicit outputs, effects, nondeterministic choice or composition of machines;
- run-time checks of input types, state types or invariants;
- model checking a machine whose `init` has no parameters (see [initialization](#initialization));
- model checking a machine with a single state field: the generated `STATES` set maps a one-element tuple pattern that Quint does not parse (`QNT000`), so add a second field;
- names that do not translate to Quint (after `-` becomes `_`, `?` becomes `_p` and `!` becomes `_x`, a name must be a letter followed by letters, digits and `_`), two names that translate to the same Quint name, and strings containing `"`, `\` or a newline in the model.

The [theory note](machine-theory.md#proposed-extensions) sketches possible extensions; none of them ship.

## Authoring and verification workflow

Put each machine in its own directory under `spec/machines/<name>/`.

| File | Required | Purpose |
| --- | --- | --- |
| `machine.fnl` | yes | One `defmachine` form. |
| `domain.fnl` | yes, for `check-machines` | The finite check domain. |
| `mutants.tsv` | no | Tab-separated `from`, `to`, `expect`, `description` rows. `expect` names a generated invariant (`deterministic`, `inv_<name>` with `-` as `_`, `allInvariants`) that must be violated, or `survives`. |
| `*_test.fnl` | recommended | Busted tests of the compiled machine. |

Commands, from cheapest to most thorough:

```sh
make test TESTS=spec/machines/<name>       # compiled-Lua tests only
make check-machine-fixtures                # the fixtures on both backends and the differential replay
make test                                  # the fast suite, which includes spec/
nix develop -c make check-machines         # library and machine tests, then the model workflow
nix develop -c make check-machines MACHINES=spec/machines/<name>
MACHINES_VERIFY=0 nix develop -c make check-machines   # skip the Apalache proofs
fennel scripts/machines/gen.fnl spec/machines/<name>/machine.fnl spec/machines/<name>/domain.fnl <out-dir>
```

`make check-machines` first runs the [fixtures](#fixtures), then `fennel scripts/test/run-tests.fnl packages/util/tests/machine spec/machines`.
Its model step discovers every `spec/machines/*/machine.fnl` unless `MACHINES` is set, and fails a machine without `domain.fnl`.
For each machine it generates a model, simulates every invariant, proves the invariants inductive and bounded with Apalache, and checks each mutant.
It needs `quint` and `apalache-mc` from `nix develop`, and is not part of `make check`.
Generated models are temporary and never checked in.

A generated model and the compiled step come from the same source, so they share any mistake in it.
Keep an independent expectation, such as handwritten tests of the behavior you intend, as the [pilot findings](executable-machines.md#findings) explain.

## Fixtures

The fixture corpus in [`spec/machines/fixtures/`](../spec/machines/fixtures/) encodes this page as handwritten cases.
Each expectation is written from the reference, never captured from a run, so a fixture can disagree with the compiled code.
The cases are Fennel data, readable without running anything.

| Path | Contents |
| --- | --- |
| `cases/*.fnl` | The corpus, one file per topic: initialization, updates, options, guards (disabled and overlapping), terminal states, numeric boundaries, steering reset and invalid source. |
| `machines/*.fnl` | Small shared fixture machines; cases may also use `spec/machines/tutorial/machine.fnl` and `spec/machines/turn/machine.fnl`. |
| `negative/corrupted.fnl` | A deliberately wrong expectation that must fail. |
| `runner.fnl` | The runner and its backends. |
| `fixtures_test.fnl` | Busted tests of the corpus and the negative controls. |

A case file returns `{:category ... :machine ... :cases [...]}`; the file's `:category` and `:machine` apply to every case that omits them.
A case has a unique `:id`, and its machine is a `:machine` path or an inline `:source`.
An inline source omits the `import-macros` line, which the runner prepends on line 1, so its line numbers are those of the string.
It then takes one of three shapes:

| Shape | Fields | Expectation |
| --- | --- | --- |
| initialization | `:init [args]`, then `:post` or `:raises` | `initial` returns exactly `:post`, or raises a message ending in `:raises`. A missing trailing argument is `nil`. |
| transition | `:pre`, `:input`, `:enabled`, then `:post` or `:raises` | `enabled` returns exactly `:enabled` and `step` returns exactly `:post` or raises a message ending in `:raises`. |
| invalid source | `:source`, `:diagnostic` | Compiling fails with exactly `:diagnostic`, as `<file>:<line>: <message>`, where the file is the case id plus `.fnl`. |

Successor states are compared field by field, so a field missing from `:post` must be absent, and integer and float values differ.
`:absent [fields]` states the same for the reader.
`:enabled :raises` and `:raises true` accept any error, for inputs that are the caller's error.
The runner passes fresh copies of `:pre` and `:input` to every transition, then requires both to be unchanged and the successor to be a different table.

Every initialization and transition case sets `:quint-domain?`.
It is `true` when the generated Quint model's `initial`, `accepts` and `successor` can express the case and must agree with it.
The machine must translate to Quint, every value must have its declared type, and every integer, including intermediate sums, must lie inside the machine's `domain.fnl` bounds where it has one.
Inside those bounds Lua and Quint integers coincide; that is what an agreed numeric boundary means.
A case set to `false` gives a `:why`, such as integer wraparound, a float input, undeclared fields or a zero-parameter `init`.
Model results do not cover those cases.
The runner does not run Quint.

To add a case, read the relevant section of this page, write the expected result by hand and run:

```sh
make check-machine-fixtures
nix develop -c make check-machine-fixtures
```

`fennel scripts/machines/fixtures.fnl [case-file ...]` runs selected files only, without the negative controls.
`--backend compiled` or `--backend interpreter` selects one backend; the default runs both.
A failure prints the case id, the first differing path (such as `post.refusals` or `enabled[2]`), the expected and actual values, the pre-state and the input.
The interpreter backend adds the deciding action's `<file>:<line>`, and a `step: disabled` line when no action was enabled.
A failure caused by the fixture itself, such as an unreadable machine, a source that does not compile or data outside the declared types, adds `kind: malformed fixture`.
A disabled step is a valid rejection, so a case that expected a successor there is an ordinary mismatch.
If the reference turns out to be wrong for a case, keep the case, add `:pending "<reason>"` and record the gap; a pending case that starts passing fails the run.

The full command also runs two negative controls, which must fail.
The corrupted expectation must fail at `post.a`.
The steering mutant from [`spec/machines/turn/mutants.tsv`](../spec/machines/turn/mutants.tsv), which no generated invariant catches, is applied to the turn source, and the corpus must fail only at `post.refusals`.

The runner calls a backend through `prepare`, `initial` and `transition`, described at the top of [`runner.fnl`](../spec/machines/fixtures/runner.fnl).
`runner.backends.compiled` compiles each machine through the `defmachine` macro.
`runner.backends.interpreter` evaluates the elaborated IR with the [reference interpreter](#reference-interpreter).

## Reference interpreter

[`spec/machines/interpreter.fnl`](../spec/machines/interpreter.fnl) evaluates the IR the elaborator produces, directly ([#731](https://github.com/acmiyaguchi/fen/issues/731)).
It covers initialization with `requires`, guards, every expression form, helper calls, enabled actions and snapshot updates.
It never calls the Fennel emitter, compiles a generated expression or runs Quint.
It is development tooling under `spec/`, and production code never requires it.

Values follow the compiled code's Lua semantics, so the two can be compared on any input.
`and` and `or` return an operand, guards test truthiness, arithmetic wraps and a missing input field raises where Lua raises.
The init requirement message is identical.
The no-match message has the same text without Lua's position prefix, which the fixtures' suffix match and the differential both ignore.
Lua's own errors, such as comparing a missing field, may differ in wording; the differential only requires both backends to raise.

`interp.analyse` returns every enabled action, the first-match selection, an overlap flag and whether the input was disabled, so an overlap is reported apart from the action the runtime takes.
`interp.shape-problem` says why a state or input lies outside the declared types; an input whose `type` names no declared kind is a valid, disabled input.
Every case it flags must be outside the Quint domain, which `fixtures.fnl` checks.

### Differential replay

[`spec/machines/differential.fnl`](../spec/machines/differential.fnl) runs the interpreter and the compiled Fennel side by side and compares enabled lists, successors and rejections.
It replays every pre-state of a machine's cases with every input of that machine's cases, and every init case's arguments.
It also explores the turn machine breadth-first from limits 1, 2, 3 and 7 with every tool choice, offering every input of [`spec/machines/turn/space.fnl`](../spec/machines/turn/space.fnl) in every reachable state.
The first mismatch prints the path, both values, the interpreter's deciding action as `<file>:<line>`, the pre-state and the input.

One command runs the corpus on both backends, the differential and every negative control, with no solver:

```sh
make check-machine-fixtures      # or: fennel scripts/machines/fixtures.fnl
```

Two controls show what each check can see:

- An emitter-only mutation: `differential.emitted-backend` evaluates the emitter's forms with `<=` emitted as `<`.
  The source, the IR and the interpreter are unchanged, and the differential reports the first mismatch at `refuse-cap` on `spec/machines/turn/machine.fnl:73`.
- A shared source defect: the steering mutant from `mutants.tsv` changes the turn source.
  Both backends agree on it, so the differential stays silent, and only the handwritten steering fixtures fail.

To reproduce one failure without a solver, run one case file on one backend, for example the deliberately corrupted expectation:

```sh
fennel scripts/machines/fixtures.fnl --backend interpreter spec/machines/fixtures/negative/corrupted.fnl
```

It prints `first difference at post.a`, the deciding action `registers.fnl:14 (action swap)` and the pre-state.
A differential mismatch is reproduced the same way, by calling `interp.analyse` on the printed pre-state and input.

Both backends share the parser and the elaborator, [`ir.fnl`](../packages/util/src/fen/util/machine/ir.fnl).
An elaboration mistake, such as a wrong type or a misread form, reaches both identically and is invisible to the differential.
The differential checks the emitter, the macro path and the interpreter's evaluation against each other; only the handwritten fixtures check the meaning of the source.
The existing Quint and Apalache evidence from `check-machines` is retained and unchanged.

## Reload limitations

A `defmachine` module reloads like any Fennel module under the development overlay.
What is checked today, on both the isolated compiler worker and the in-process fallback:

- `/reload` folds each module's literal `import-macros` targets, and the modules those macro modules literally `require` at compile time, into its fingerprint ([`fen.util.macro_deps`](../packages/util/src/fen/util/macro_deps.fnl)).
  An edit to `macros.fnl`, `ir.fnl` or `fennel.fnl` therefore recompiles every machine that imports the macro.
- The in-process path drops the importer's macro modules from `fennel.macro-loaded` before every recompile, and the worker reports the macro texts it read so an edit during compilation commits a retry fingerprint instead of a stale expansion.
- A failed expansion is reported with its location, the last working machine keeps running, and the next reload retries without touching the consumer.
- The packaged launcher puts `--dev-path` roots on Fennel's macro path, so overlay machines resolve the machine macros in the Nix build and in the worker.
- [`spec/machines/turn/reload_test.fnl`](../spec/machines/turn/reload_test.fnl) and the loader's macro reload tests check these paths; [#726](https://github.com/acmiyaguchi/fen/issues/726) records the evidence.

Outside that guarantee, as [development](development.md#fennel-macros) details:

- dynamic macro module names, macro modules whose source cannot be resolved on `fennel.macro-path`, and Lua macro modules are not fingerprinted, so an edit to one needs an edit to the importer on the worker path or a restart on the in-process path;
- the test compile cache can store a stale expansion when a macro module changes inside one test process (see the [pilot findings](executable-machines.md#findings));
- an interactive TUI `/reload` of a machine was not exercised directly;
- a shipped module using `defmachine` needs a macro searcher in the embedded archive, which has none; only `--dev-path` / `FEN_DEV_PATH` roots are on the launcher's macro path;
- after `switch-worktree!`, the compiler worker still resolves macros through the old `FEN_DEV_PATH`.

[#737](https://github.com/acmiyaguchi/fen/pull/737) verified freshness on the isolated worker and the in-process fallback, including edits during compilation and retry after a failed expansion ([#726](https://github.com/acmiyaguchi/fen/issues/726)).
A fresh start compiles every module from current sources.
