# VR Room Designer — Live Demo Script

**Runtime:** 3–5 minutes · **Cast:** two presenters — **A** (host / narrator) · **B** (demo driver)

**How to use this script**
- Bracketed lines `[like this]` are on-screen actions, not spoken.
- Target ~140 words per minute; the spoken text runs ~3 minutes, and the live clicks + pauses stretch it toward 4–5. Let the demo breathe.
- If you're running long, the **Image → 3D** and **Scaling & doors** beats are the safest to trim.

---

## 1. Intro — what it is _(~0:30)_

**A:** Hi everyone — this is **VR Room Designer**. It turns a real room, or any floor plan, into a 3D space you can design just by *typing* what you want.

**B:** It runs live on a webcam feed inside the Godot engine. No modeling skills, no menus to hunt through — you describe the room in plain English and it builds it.

**A:** And the AI that does the heavy lifting runs locally, so nothing about your space leaves your machine. Let's show you.

---

## 2. Natural-language placement — the core idea _(~0:45)_

**B:** [type `put a sofa on the north wall`] I'll just type one command… and there's the sofa — real-world scale, snapped neatly against the wall.

**A:** Behind the scenes a language model reads that sentence and turns it into an action: **add**, **move**, or **remove**. So something like "a big bookshelf on the east wall" just works.

**B:** [type `add a lamp` / place a chair] And these aren't plain boxes — the furniture has real materials, cushions, legs… and the lamp actually casts light into the room.

**A:** You design by conversation, not by dragging.

---

## 3. Step inside — first-person & realistic rooms _(~0:45)_

**A:** The rooms are built to feel real — opaque walls, wood floors, soft shadows.

**B:** [click **Walk**] And you can step inside. This is first-person mode — WASD to move, mouse to look around. You're standing in the room you just designed.

**A:** [click back to **Orbit**] Back in the overview, the walls between you and the room fade away — a dollhouse cutaway — so you can always see the interior.

**B:** Clean handoff between "walk it like it's real" and "edit it from above."

---

## 4. Tools — doors & scaling _(~0:30)_

**B:** [open Doors / add a door] There's a door tool to cut real openings into any wall.

**A:** And two independent sliders — one scales the room shell, the other scales all the furniture — so you can fit the proportions to whatever space you're modeling.

---

## 5. Floor plans — the standout feature _(~0:50)_

**A:** Now the part we're most proud of. Instead of a webcam, give it a **floor-plan image**.

**B:** [load a floor plan] It analyzes the image completely offline — detects each separate room, builds clean, uniform walls welded into one continuous structure, and color-codes every room's floor.

**A:** Red, green, cyan, purple — each space is instantly readable at a glance.

**B:** [type `put a bed in room D`] And now you furnish by room name — "put a bed in room D" — and it goes exactly where it should.

---

## 6. Image → 3D — from a photo _(~0:30)_

**A:** One more. From a single photo of a real object…

**B:** [run Image → 3D] …it generates a 3D model of that object — locally — and drops it straight into the scene.

**A:** So real furniture you already own can live in the design.

---

## 7. Close _(~0:20)_

**A:** So that's three ways in — a webcam, a floor plan, or a single photo — and one designer that understands plain language.

**B:** Fast, conversational, and private, because the AI runs on your own machine.

**A:** That's **VR Room Designer**, built with Blender and Godot.

**B:** Thanks for watching!

---

### Quick shot list (for whoever's recording)
1. Empty room over webcam → type sofa → furniture appears
2. Walk mode flythrough → back to orbit cutaway
3. Add a door, nudge the scale sliders
4. Load floor plan → color-coded rooms → furnish a named room
5. Image → 3D result dropped in
6. Final wide shot of a finished room
