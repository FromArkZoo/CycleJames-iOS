#!/bin/zsh
# build.zsh [kit|look|gear|bike|jacket]...: makes the rider from his sources and packs him into the app. All of it takes about four minutes.
#   kit: cloth and flat patterns; look: print and skin; gear: helmet, glasses, shoes; bike: frame, bar, saddle,
#   bottle; jacket: the jacket and how he puts it on (over two minutes, most of it cloth). None named: everything.
set -e
R=${0:A:h:h:h:h}; S=$R/scripts/courses/rider; B=$R/scripts/courses/debug/rider/build; mkdir -p $B; cd $S
py() { uv run -q --with numpy,scipy,pillow python $@ }
do=($@); (( $#do )) || do=(kit look gear bike jacket)
if (( $do[(Ie)kit] )); then py kit.py $B; py flatten.py $B flat jersey shorts socks mitts | tail -1; fi
p=()
if (( $do[(Ie)look] )); then py paint.py $B & p+=$!; py skin.py $B & p+=$!; fi
if (( $do[(Ie)gear] )); then py gear.py $B & p+=$!; fi
if (( $do[(Ie)bike] )); then py bike.py $B & p+=$!; fi
for q in $p; do wait $q; done
if (( $do[(Ie)jacket] )); then
  py jacket.py $B; { py flatten.py $B flat_jacket jacket | tail -1; py paint.py $B jacket | tail -1 } & q=$!; py dress.py $B | tail -1; py anchors.py $B | tail -1; wait $q
  py export_jacket.py $B $R/CycleJames/Resources/CourseTextures; (( $#do == 1 )) && exit 0
fi
py export.py $B $R/CycleJames/Resources/CourseTextures | cut -c1-420
