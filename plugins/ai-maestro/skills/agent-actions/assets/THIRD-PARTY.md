# Third-party code in this folder

| File | What | Licence |
|---|---|---|
| `three-gltf.min.js` | three.js r158 plus GLTFLoader, bundled with esbuild into one global-`THREE` script | MIT, see `three.LICENSE` |
| `cannon-es.min.js` | cannon-es 0.20.0, bundled with esbuild into one global-`CANNON` script | MIT, see `cannon-es.LICENSE` |
| `scene-kit.js` | Small helper written for this skill (WebGL check, 30 fps cap, pause when hidden, reduced motion) | Apache-2.0, same as the skill |

The libraries are checked in, not fetched, because a canvas page runs in a sandbox with no network access. How to rebuild them is at the end of `references/3d-pages.md`.
