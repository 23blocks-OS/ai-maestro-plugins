# 3D and cinematic pages

Opt-in. Use it when the user asks to "explain this", for a presentation, a meeting-room page or an intro scene. Do not use it for reports, tables, status pages or approval cards: motion gets in the way of reading.

Tested 2026-12-02: WebGL works in the dashboard Canvas tab (ANGLE Metal, 30 fps) and in a normal browser.

## How

1. Copy a template from `templates/` and edit only its `page-data` JSON block.
2. Build it: `CANVAS_DIR=~/.aimaestro/agents/$AIM_AGENT_ID/canvas; scripts/build-3d-page.sh templates/explain.src.html "$CANVAS_DIR/my-page.html"`. The script inlines `assets/three-gltf.min.js` (three.js r158 plus GLTFLoader, about 690 KB) and `assets/scene-kit.js`, because a canvas cannot load a CDN. A built page is about 700 KB: do not build one for a page that needs no 3D.
3. Tell the user to refresh the Canvas tab.

| Template | For |
|---|---|
| `cube.src.html` | WebGL test only; reports GPU and fps with `maestro.send('custom','webgl',...)` |
| `explain.src.html` | Step-by-step explainer: 3D nodes and edges, flowing dots on the active edge, caption, Back/Next, arrow keys. Reports the step with `maestro.send('select','step')` |
| `model.src.html` | Shows a Blender `.glb`: `GLB=model.glb scripts/build-3d-page.sh templates/model.src.html out.html` inlines it as base64; the page loads it with GLTFLoader, centres it and rotates it slowly |
| `bom.src.html` | Assembly plus bill of materials: click a part or a BOM row to highlight it, exploded-view slider, drag to rotate, wheel to zoom. Model part names are `<group>_<n>`; the page checks that each BOM quantity matches the parts found in the model. Worked example: `examples/engine/` (`engine.py` builds a 31-part inline-4 in Blender in under 3 s, `engine.glb` is 140 KB; page is 890 KB) |
| `physics.src.html` | Rigid-body physics with cannon-es: Scatter drops every model part as a box with its real size and mass, Reassemble animates them back, gravity slider, drag to orbit. Uses the `<!--PHYSICS-->` marker (adds about 120 KB; page about 1 MB) |
| `particles.src.html` | Three-body gravity: presets (stable figure-eight, chaotic, sun and two planets), mass sliders, trails, and an energy-drift readout as the accuracy check. Own leapfrog integrator, no library (page about 700 KB) |
| `engine-run.src.html` | Running four-stroke engine driven by crank angle: slider-crank piston and rod geometry, valve lift, spark and combustion glow, live stroke table in firing order 1-3-4-2, scrubbable angle (works with reduced motion) |
| `pool.src.html` | Pool table on cannon-es: 16 balls, six pockets, scratch rule, slingshot aiming, sliders for ball bounce, cushion bounce and cloth drag. Units are decimetres so the solver stays accurate |
| `compare.src.html` | Before and after as two bar sets with a slider (scissor split, no animation loop) |

## Rules (the scene kit enforces them; keep them if you write a scene by hand)

- Check WebGL; if missing, show the text fallback. The page must still make sense without 3D (the explainer keeps its captions).
- Cap at 30 fps, pause when the tab is hidden, pixel ratio at most 2.
- Reduced motion (`prefers-reduced-motion`): no animation loop; draw still frames on each step.
- Colours as tokens for light and dark. No credentials in `maestro.send` data.
- Keep a page under about 8 MB with media. One scene per page; dispose nothing you do not create.

## Blender (tested 2026-12-02 on an M4 Max, Blender 5.3.0, `brew install --cask blender`)

Blender makes assets; it does not run in the page.

- **Run it headless:** `/Applications/Blender.app/Contents/MacOS/Blender -b -P scripts/blender-scene.py -- BLENDER_EEVEE`. The script builds a scene, renders a still and exports `model.glb`.
- **Measured:** EEVEE 960x540 still, 8.5 s. Cycles (Metal) 960x540, 64 samples, 166 s for one small frame, mostly first-run shader compilation (later full-HD renders took 15 to 25 s, see "Film quality" below). Ask before a long Cycles render and tell the user it will heat the machine.
- **Model into a page:** `GLB=model.glb scripts/build-3d-page.sh templates/model.src.html "$CANVAS_DIR/model.html"`. A 9.6 KB sphere and a 140 KB engine loaded and rendered correctly. No Draco or Meshopt decoder is bundled, so export uncompressed: `gltf-transform optimize in.glb out.glb --compress false` (needs `npm i -g @gltf-transform/cli`). Keep a model under about 2 MB.
- **Still image:** a rendered PNG goes in as `<img src="data:image/png;base64,...">`, WebP preferred. **Short loop:** render frames, `ffmpeg` to WebM, 3 to 6 seconds, under 4 MB, `<video autoplay muted loop playsinline>` with a poster.
- **Tested:** a 31-part engine (separate named meshes, a translucent part, per-part materials) loads and picks correctly; part counts matched the BOM.
- **Not tested yet:** image textures, animation export, video embeds, Draco, models over 1 MB, touch/pinch gestures.

Cheaper options first: CSS and SVG animation, canvas 2D, then three.js, then Blender-made assets, then pre-rendered video.

## Rebuilding the bundle

`npm i three@0.158.0 esbuild`; entry file: `import * as T from 'three'; import {GLTFLoader} from 'three/examples/jsm/loaders/GLTFLoader.js'; window.THREE={...T,GLTFLoader};` then `npx esbuild entry.js --bundle --minify --format=iife --legal-comments=none --outfile=three-gltf.min.js`.

## Gotchas found while testing

- JSON in `page-data` must be strict: write `0.5`, never `.5`. The build script now stops with a message if a block is invalid (it failed twice before the check existed).
- Put each marker (`<!--THREE-->`, `<!--KIT-->`, `<!--GLB-->`; `<!--GLB:required-->` in a page that cannot work without a model, so the build stops when `GLB` is not set) on its own line.
- Test a built page in a browser and read the console before telling the user it works; a syntax check does not catch a missing library or bad data.

## Physics (cannon-es)

Opt-in with `<!--PHYSICS-->` in the template. Pure JavaScript (no WebAssembly), so it inlines like three.js. Rules that made the engine demo behave: boxes from each mesh's local bounding box times its node scale; parts collide with the floor only for the first 0.5 s (they start overlapping, and enabling part-to-part contact at once explodes the scene); damping and sleeping on so a settled pile costs no CPU; a 1/60 s fixed step with at most 3 substeps. Use it for teardown, drop and stack explainers; mechanisms (crank and piston motion) are better as plain kinematics. Tested: 31 parts settled in about 7 s and reassembled; not tested: stacking tall piles, convex or mesh colliders, touch input.

## More gotchas (found building particles, the running engine and pool)

- Do not name a page variable `top`, `parent`, `name`, `status` or `length`: they are browser globals and `let top` throws and kills the whole script.
- cannon-es has no static friction: balls creep for tens of seconds. Stop them below a speed threshold (`pool.src.html`: under 0.25 units/s, damp by 0.85 per frame) and use that same threshold for "at rest".
- Small fast bodies tunnel: use decimetre units, a 1/240 s step and cap shot speed (pool: 4 m/s) so a ball moves less than its radius per step.
- Check a derived quantity, not only a screenshot: the engine page's rod length stays 1.1000 at every crank angle, the three-body page's energy drift stays near 0.0000%, the pool page counts a scratch.
- Not tested for any of these three pages: touch input, the dashboard Canvas tab (tested in a headless browser), long runs (hours), pointer-drag aiming on the pool page (shots were fired through the page's own function).

## Making a scene look real without any asset files (pool table)

Everything is generated in the page, so nothing is downloaded: canvas-drawn textures (felt noise with head string and spots, wood grain, ball colours with numbers), a rounded wooden rail from `ExtrudeGeometry` with a bevel, sloped cushions extruded from a profile, a cloth `ShapeGeometry` with six real holes plus a black pocket cup and leather rim, pearl sights, `MeshPhysicalMaterial` balls with clearcoat, a spotlight with soft shadows, ACES tone mapping, and an environment map built at load time with `PMREMGenerator` from a dark room with three bright panels (gives balls a window-like reflection). The cue stick tilts, pulls back with the aim and strikes before the shot is applied. Tested at about 830 KB per page.

Look-and-feel gotchas: a solid box under the cloth hid the cloth and the pocket holes (keep it lower than the cloth); wood read as orange until the material colour was darkened and roughness raised to 0.55; browsers refuse `setPointerCapture` on synthetic test events, so wrap it in try/catch.

## Film quality: render it, do not run it live (pool table)

A live three.js page cannot match path-traced light: soft shadows from a real lamp, reflections of the room in a glossy ball, light scattering in haze, true depth of field. For a "movie quality" look, model the scene in Blender and render stills (or a short clip) with Cycles, then show them in a page. The interactive version stays a separate, simpler scene.

`examples/pool/pool_scene.py` builds the table in metres (9 ft, real ball size): felt with sheen and a fine bump, mitred sloped cushions, a lacquered walnut rail made by boolean cuts and bevels, leather pocket rims and cups, brass corner plates, pearl sights, skirt and legs, 16 balls with clearcoat, stripes from a shader, number patches, a cue stick, one warm spot lamp, two faint rim lights and a thin haze volume. Run: `Blender -b -P pool_scene.py -- CYCLES OUTDIR 1920 1080 384 close` (shots: `close` or `wide`).

Measured on an M4 Max, Cycles on the Metal GPU: 1920x1080 at 384 samples with denoising took 25 s (close-up) and 15 s (wide). The earlier 166 s test was shader compilation, not rendering. A 90-frame clip at 960x540 would take roughly 5 to 6 minutes.

What made it look filmic, in order of effect: one hard-edged cone of light with the room left dark; depth of field (f/2 to f/3.2); a low camera; haze in the cone; felt kept dark and desaturated; AgX view transform with High Contrast.

Mistakes to avoid: area light of 900 W at 1 m blew everything out (use about 150 W, or a 520 to 620 W spot); sheen weight 1 turned the felt mint green (use 0.3); wave texture distortion 6 made the wood look hammered (use 2, stretch the grain along one axis); a number placed 0.1 percent above a patch was hidden inside it (place text about 1 percent above); a camera ahead of the cue sees no cue, so put the camera beside it for the close-up; haze density 0.12 turned the room into brown fog (use 0.035).

Not done: a camera-move clip, baking the Blender table into the live page, and sound. The renders are 2 MB each as PNG and about 65 KB as JPEG for embedding.
