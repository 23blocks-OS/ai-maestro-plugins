#!/bin/sh
# Usage: [GLB=model.glb] build-3d-page.sh templates/model.src.html "$CANVAS_DIR/page.html"
# Inlines assets/three-gltf.min.js at <!--THREE--> and assets/scene-kit.js at <!--KIT-->; one marker per line.
# <!--PHYSICS--> inlines assets/cannon-es.min.js (cannon-es 0.20, about 130 KB) only for pages that ask for it.
# With GLB set, replaces <!--GLB--> (or <!--GLB:required-->, which stops the build without GLB) by the model as base64 JSON. A sandboxed canvas cannot load a CDN or a file.
set -e
[ -z "$GLB" ] || [ -f "$GLB" ] || { echo "GLB file not found: $GLB" >&2; exit 1; }
[ -n "$GLB" ] || ! grep -q "<!--GLB:required-->" "$1" || { echo "$1 needs a model: set GLB=model.glb" >&2; exit 1; }
D=$(cd "$(dirname "$0")/.." && pwd)
python3 -I -c 'import re,json,sys;[json.loads(m) for m in re.findall(r"<script type=\"application/json\"[^>]*>(.*?)</script>",open(sys.argv[1]).read(),re.S)]' "$1" || { echo "invalid JSON in a page-data block of $1 (numbers need a leading 0, no trailing commas)" >&2; exit 1; }
GLBFILE=$(mktemp); [ -n "$GLB" ] && { printf '<script type="application/json" id="glb">{"b64":"' ; base64 < "$GLB" | tr -d '\n'; printf '"}</script>\n'; } > "$GLBFILE"
awk -v three="$D/assets/three-gltf.min.js" -v kit="$D/assets/scene-kit.js" -v phys="$D/assets/cannon-es.min.js" -v glb="$GLBFILE" '
function inl(f,n,  l){print "<script>"; if(n!="")print "/*! " n " */"; while((getline l < f)>0) print l; close(f); print "</script>"}
function raw(f,  l){while((getline l < f)>0) print l; close(f)}
/<!--THREE-->/{inl(three,"three.js r158 | Copyright 2010-2023 three.js authors | SPDX-License-Identifier: MIT");next} /<!--KIT-->/{inl(kit,"");next} /<!--PHYSICS-->/{inl(phys,"cannon-es 0.20.0 | Copyright 2015 cannon.js Authors | SPDX-License-Identifier: MIT");next} /<!--GLB/{raw(glb);next} {print}' "$1" > "$2"
rm -f "$GLBFILE"
echo "wrote $2 ($(wc -c < "$2") bytes)"
