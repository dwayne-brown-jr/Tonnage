# Photo credits

Session photos are from Pexels, used under the [Pexels licence](https://www.pexels.com/license/)
(free to use and modify, attribution not required). They are shown in black and white by
`SessionArtwork`. Do not use them in the app icon, logo or other trademark material.

| Asset | Used for | Source |
|---|---|---|
| `session-push` | Push-focus sessions | https://www.pexels.com/photo/a-man-using-barbell-11433060/ |
| `session-squat` | Squat-focus sessions | https://www.pexels.com/photo/man-lifting-a-barbell-13106591/ |
| `session-pull` | Pull-focus sessions | https://www.pexels.com/photo/man-doing-pull-ups-7672103/ |
| `session-hinge` | Hinge-focus sessions | https://www.pexels.com/photo/man-powerlifting-at-indoor-gym-40279394/ (Uiliam Nörnberg) |
| `session-default` | Anything without its own photo | https://www.pexels.com/photo/high-angle-shot-of-a-woman-putting-talc-in-her-hands-7674490/ |

## Movement photos

One photo per kind of exercise; `SessionArtwork.movementAsset(for:)` decides which exercises use which.

| Asset | Source |
|---|---|
| `move-overhead` | https://www.pexels.com/photo/4720785/ |
| `move-row` | https://www.pexels.com/photo/29575475/ |
| `move-pulldown` | https://www.pexels.com/photo/31329758/ |
| `move-dumbbell-press` | https://www.pexels.com/photo/11433059/ |
| `move-goblet` | https://www.pexels.com/photo/14020554/ |
| `move-lunge` | https://www.pexels.com/photo/29825236/ |
| `move-leg-machine` | https://www.pexels.com/photo/13315489/ |
| `move-calf` | https://www.pexels.com/photo/13965339/ |
| `move-curl` | https://www.pexels.com/photo/14085134/ |
| `move-triceps` | https://www.pexels.com/photo/32085384/ |
| `move-dips` | https://www.pexels.com/photo/16752666/ |
| `move-pushup` | https://www.pexels.com/photo/14679051/ |
| `move-cable` | https://www.pexels.com/photo/5327495/ |
| `move-shoulders` | https://www.pexels.com/photo/29793977/ |
| `move-core` | https://www.pexels.com/photo/21299607/ |
| `move-cardio` | https://www.pexels.com/photo/37785332/ |
| `move-bike` | https://www.pexels.com/photo/36080209/ |
| `move-rower` | https://www.pexels.com/photo/6551064/ |
| `move-glute` | https://www.pexels.com/photo/11661714/ |

To add a photo, drop an image set into `Tonnage/Assets.xcassets` named `session-<focus word>`,
`session-<session name>`, `move-<movement>` or `exercise-<exercise name>` (lowercase, words joined by `-`).
