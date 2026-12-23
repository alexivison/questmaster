---
name: class-avatar
description: For working on the Questmaster codebase itself (not for users of the questmaster CLI). The class avatar - the animated pixel-art figure of the attached master's class standing just above the session banner in the tracker - and a worker's familiar in the same slot: their per-class animation.json and sprite art (Resources/Sprites and Resources/Familiars), poses, cues, the idle (breathing, blink, fidgets, idle effects), the calling-out bubble and the avatar slot. Read before changing any of it or adding a class's art or a familiar's.
---

# Class avatar

The attached master's class stands as an animated sprite just above the session banner at the bottom of the tracker. An attached
worker shows its master's class's familiar in the same slot: the same director and timings, its own poses, and no cues. An attached
master's live workers' familiars stand in the Worker Log, small, over their tabs (`WorkerLogSpriteStage`, App, and `WorkerLogSprites`, Core). The Battle Report's detail pane stands the selected session's figure at the left of its message field, inside the box, playing what the tracker's avatar plays, a familiar at the master's Small pixel (`references/behaviour.md`, *Where it shows*). Settings → Display sets one size preset for the attached sprite. Core decides
what it does (`TrackerAvatarDirector`, `TrackerAvatarPose`, `TrackerAvatarAnimation`, `TrackerAvatarCatalog`, all pure and tested); the App
target draws it (`TrackerAvatar*`). Each class's art is one folder of PNGs plus its `animation.json` in `Resources/Sprites/<class>/`, and each
familiar's in `Resources/Familiars/<class>/`; both are made by a sprite pipeline outside this repo, and the palettes are documented in
`docs/sprites/palettes/`. The familiars come from `~/Code/questmaster-sprites/tools/familiar-ship/` (its converter builds the folders
from the frozen art; rerun it, then copy the PNGs and `animation.json` byte for byte).

| Changing | Read |
|---|---|
| A class's `animation.json`, its art, the idle or the bubble | `references/animation-file.md` |
| A familiar's `animation.json` and art, its pose set, its bubble and size | `references/animation-file.md` (Familiars) |
| Which pose shows when, cues, bows, finishes and enters, the slot, Reduce Motion | `references/behaviour.md` |
| A worker's familiar's poses and which art a worker draws | `references/behaviour.md` (Familiars) |
| The workers' familiars in the Worker Log: sizes, outline, entrance | `references/behaviour.md` (Worker Log familiars, Entrance) |

Every bundled class must have all its frames, stand with its feet on the baseline and fit the slot's height. A familiar
is held to the same: its frames, its bubble, its sole on the baseline, and its figure inside the slot's width and height.
`TrackerAvatarAnimationTests.swift` reads the classes' `animation.json` (a new or changed class needs its expected
values updated there) and `TrackerAvatarFamiliarTests.swift` covers a familiar's file, its poses and the worker's choice
of art. Neither decodes the PNGs, so check new art in a render.

Recording what a class does, off-screen (DEBUG): `RENDER_ONLY=tracker-avatar-idle-motion` records the selected class's
  authored idle and a forced blink as a class-specific GIF (`AVATAR_CLASS=wizard`, for example). The avatar recordings (`RENDER_ONLY=avatar-report-catch`, `avatar-message-release`, ...; `AVATAR_CLASS=cleric`
  picks the class) record the slot at real speed into `<name>-frames/`.
  `RENDER_ONLY=master-scale-sheet` (about four minutes) samples every master's poses in the shell and writes its widest effect frame, the
  two full companies, and `master-scale-sheet.png` (the copy in `docs/sprites/renders/` is the one the PR shows).
