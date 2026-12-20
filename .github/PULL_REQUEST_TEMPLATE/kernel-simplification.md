## Kernel simplification

See [the measurement guide](../../docs/kernel-baseline.md) for commands and counting rules.

### Before and after

- Behavior, owner, dependency or implementation removed:
- Contract it preserves and the checks that prove it:
- Negative control showing those checks catch a regression:

### Line report

Paste `lua scripts/architecture/kernel-diff.lua origin/main`, which compares against the merge base.

| Group | Added | Deleted | Net |
| --- | ---: | ---: | ---: |
| core | | | |
| production | | | |
| tests | | | |
| specs | | | |
| docs | | | |
| generated | | | |
| other | | | |

A net deletion claim needs negative production net, not only negative core net.

### Interfaces, owners and edges

Diff the sorted `scripts/architecture/inventory.lua` output at the merge base and the candidate.

- Exports, supported APIs, registration kinds, hooks or event types added:
- Exports, supported APIs, registration kinds, hooks or event types removed:
- Persistent state or decision owners added or removed:
- Boundary edges added or removed:
- Headless static and observed closure changes:

### Growth

Explain every added interface, owner, edge or closure module, even when lines fell.
For example, moving a core module unchanged into an extension and adding a small adapter gives core a large negative net while production grows and a new boundary edge or decision owner can appear.
