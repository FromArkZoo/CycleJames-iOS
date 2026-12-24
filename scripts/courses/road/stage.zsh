#!/bin/zsh
# stage.zsh build | shoot outdir W H name=s,x,height,turn,down,lens[,key:value] ...
# The Stelvio's tarmac alone, drawn on this Mac by the app's own code (stage/main.swift): the road's real line, width and height
# between its gravel verges, without the land. Rebuilt when a source is newer; a few seconds a run, where the Simulator takes minutes.
set -eu
R=${0:A:h:h:h:h}; D=$R/scripts/courses/debug/road/build; mkdir -p $D
C=$R/CycleJames/Courses/Scene
F=($R/scripts/courses/road/stage/main.swift $C/Alps/AlpsTarmac.swift $C/Alps/AlpsShaders.swift $C/Alps/AlpsWeather.swift $C/Post/CoursePost.swift)
# Of the files that need the whole app, only the parts the road does.
python3 - $C $D/Parts.swift.new <<'P'
import re, sys
from pathlib import Path
C = Path(sys.argv[1])
def part(file, start, end="\n}\n", plus=0):
    s = (C / file).read_text(); i = s.index(start); return s[i:s.index(end, i) + len(end)] + "\n"
out = "import AppKit\nimport Metal\nimport SceneKit\nimport simd\ntypealias UIColor = NSColor\n"
out += part("Alps/AlpsMesh.swift", "struct AlpsMesh {")
out += "enum Noise {\n" + part("Alps/AlpsMesh.swift", "    private static func noise(", "\n    }\n").replace("private static", "static") + "}\n"
sun = (C / "Alps/AlpsSun.swift").read_text(); sun = sun[sun.index("extension AlpsShaders {"):]
i = sun.index("    static let hasLightHook"); j = sun.index("\n    }()\n", i) + 9
out += sun[:i] + "    static let hasLightHook = true\n" + sun[j:]
m = re.findall(r"static let (?:halves|depths|fades)\b.*", (C / "Alps/AlpsSun.swift").read_text())
out += "enum AlpsSunMap {\n    " + "\n    ".join(m) + "\n}\n"
w = (C / "World/WorldMesh.swift").read_text()
i = w.index("struct WorldRandom {"); out += w[i:w.index("\n}\n", i) + 3]
i = w.index("func smoothstepF"); out += "@inline(__always) " + w[i:w.index("\n}\n", i) + 3]
out += """
enum RiderMaterials { static let skyBody = "" }
enum AlpsCaster { enum Kind { case none }; init(kind: Kind, vertices: MTLBuffer, indices: MTLBuffer, count: Int, wide: Bool, stride: Int, middle: SIMD3<Float>, radius: Float) { fatalError() } }
final class AlpsNode: SCNNode { var casters: [AlpsCaster] = [] }
"""
Path(sys.argv[2]).write_text(out)
P
cmp -s $D/Parts.swift.new $D/Parts.swift || mv $D/Parts.swift.new $D/Parts.swift
F+=$D/Parts.swift
new=0; [[ -x $D/stage ]] || new=1; for f in $F; do [[ $f -nt $D/stage ]] && new=1; done
(( new )) && xcrun swiftc -Onone -D DEBUG -swift-version 5 -suppress-warnings -o $D/stage $F
[[ ${1:-build} == build ]] && exit 0
export CJ_ROOT=$R
mkdir -p $2
exec $D/stage "$@"
