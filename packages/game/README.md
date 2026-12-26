# game

The glue of the fixed-step loop and physics: `Loop`, `Link`, `Mirror` and `Replay`.

## Limits

| Limit | Value |
| --- | --- |
| Replay note | a view at most 3 steps old; an older or lost view is noted as 0, and a replay does not force it |
| Mirrors | a proxy lags by the latency of the home world; a full guest world skips the body and tries again in the next step |
| Cosmetic worlds | never hold a step |
| Host | no import of roc-boink; the app gives the frame input and reads `Loop.out` |

## Determinism

Gameplay worlds give the results in step order. Use a `Fixed` latency, or a `Replay` note with `WhenReady`, for a replay. Cosmetic worlds must not change game state.
