#!/bin/zsh
# stage.zsh build | bike out.obj | shoot outdir W H name=yaw,pitch,distance,height,lens[,key:value] ...
# The rider alone, drawn on this Mac by the app's own code (stage/main.swift). Rebuilt when a source is newer.
set -eu
R=${0:A:h:h:h:h}; D=$R/scripts/courses/debug/rider/build; mkdir -p $D
C=$R/CycleJames/Courses
F=($R/scripts/courses/rider/stage/main.swift $C/Scene/Rider/*.swift $C/Scene/GraphicsQuality.swift $C/Scene/Post/CoursePost.swift $C/Sim/RideSnapshot.swift)
# RoutePose alone: the rest of the route model needs the course files.
python3 - $C/Model/CourseRoute.swift > $D/RoutePose.swift.new <<'P'
import sys, re
s = open(sys.argv[1]).read(); i = s.index("struct RoutePose"); print("import simd\n" + s[i:s.index("\n}\n", i) + 3])
P
cmp -s $D/RoutePose.swift.new $D/RoutePose.swift || mv $D/RoutePose.swift.new $D/RoutePose.swift
F+=$D/RoutePose.swift
new=0; [[ -x $D/stage ]] || new=1; for f in $F; do [[ $f -nt $D/stage ]] && new=1; done
(( new )) && xcrun swiftc -O -D DEBUG -swift-version 5 -suppress-warnings -o $D/stage $F
[[ ${1:-build} == build ]] && exit 0
export CJ_ROOT=$R
[[ $1 == shoot || $1 == view ]] && mkdir -p $2
exec $D/stage "$@"
