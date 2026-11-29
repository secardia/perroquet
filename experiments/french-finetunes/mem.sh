#!/bin/zsh
# Real RAM cost of each model. The ANE keeps the weights in kernel wired memory, attributed to no process
# (ffrunner ~65 MB footprint, aned ~3 MB), so measure the system "wired down" delta around a load:
# idle 6 s, read wired, load + transcribe 5 files (ffrunner hold), read wired, quit, check it falls back.
# Quit Perroquet first (it uses the ANE too). No sudo needed.   ./mem.sh  (writes results/wired-mem.txt)
cd ${0:A:h}
B=../../build
python3 -c "import json;json.dump(json.load(open('manifest.json'))[:5],open('$B/m5.json','w'))"
w() { vm_stat | awk '/wired down/ {gsub("\\.","",$4); print int($4*16384/1048576)}'; }
for r in 1 2 3; do
  for v in base:int8 base:int8v2 oriloq:int8 oriloq:int8v2 archime:int8 archime:int8v2; do
    m=${v%:*}; p=${v#*:}
    sleep 6; a=$(w)
    coproc $B/ffrunner/release/ffrunner hold $B/ff-models/$m $p $B/m5.json $B/ff-wav
    read -p line; sleep 2; b=$(w)
    print -p; wait; sleep 6; c=$(w)
    echo "$m-$p r$r wired +$((b-a)) MB loaded, $((c-a)) after exit"
  done
done | tee results/wired-mem.txt
