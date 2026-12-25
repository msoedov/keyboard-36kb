#!/bin/sh
# Downloads the weights and word list from Hugging Face (Apache-2.0).
set -eu
cd "$(dirname "$0")"
base=https://huggingface.co/makes-sense/keyboard-36kb/resolve/main
get() { mkdir -p "$(dirname "Models/$2")"; curl -fL "$base/$1" -o "Models/$2"; }
get packed/words.txt words.txt
for f in config.json model.safetensors; do
    get "model-8bit/$f" "s0/$f"
    get "larger/s4-balanced/model-8bit/$f" "s4/$f"
done

# Ukrainian: word frequencies (hermitdave/FrequencyWords, CC BY-SA 4.0) and sentences (Tatoeba, CC BY 2.0 FR)
work=$(mktemp -d)
mkdir "$work/data" "$work/bin"
curl -fL https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018/uk/uk_50k.txt \
    -o "$work/data/words.txt"
curl -fL https://downloads.tatoeba.org/exports/per_language/ukr/ukr_sentences.tsv.bz2 -o "$work/data/s.tsv.bz2"
bunzip2 "$work/data/s.tsv.bz2"
swiftc -O -suppress-warnings tools/build-ukrainian.swift -o "$work/bin/build"
"$work/bin/build" "$work/data/words.txt" "$work/data/s.tsv" Models/uk
rm -rf "$work"
