# input

Actions, contexts, modifiers, triggers and rebinding.

## Limits

| Limit | Value |
| --- | --- |
| Actions | `index` is below 64; a higher index never fires |
| Two-axis values | actions with an index below 8 only |
| Pressed, released, mouse motion | in the first fixed step of a frame only |

## Determinism

`Mapper.eval` is a pure function of the mapper, the contexts, the controls value and the time. A replay of the same facts gives the same actions.
