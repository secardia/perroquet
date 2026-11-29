#!/bin/zsh
# Speed and memory, one process per run: 3 rounds, variant order rotated each round (spreads thermal drift),
# each timed run preceded by a short priming run so the ANE compile cache is warm (the app's normal case).
#   ./bench.sh   (writes results/bench/<variant>-r<round>.json)
set -e
cd ${0:A:h}
B=../../build; R=$B/ffrunner/release/ffrunner
mkdir -p results/bench
python3 -c "import json;json.dump(json.load(open('manifest.json'))[:5],open('$B/m5.json','w'))"
V=(base:int8 base:int8v2 oriloq:int8 oriloq:int8v2 archime:int8 archime:int8v2)
for round in 1 2 3; do
  for i in {1..${#V}}; do
    v=${V[$(( (i + round*2 - 3) % ${#V} + 1 ))]}; m=${v%:*}; p=${v#*:}
    $R bench $B/ff-models/$m $p $B/m5.json $B/ff-wav /dev/null > /dev/null
    $R bench $B/ff-models/$m $p manifest.json $B/ff-wav results/bench/$m-$p-r$round.json
  done
done
