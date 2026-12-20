# Setext golden fixtures (astra-404)

Differential fixtures for the Setext pre-pass in `Sources/CedricCore/Folding.swift`, checked by
`Tests/CedricCoreTests/Astra404bSetextGoldenTests.swift`.

| File | Seed | Docs | Oracle |
|---|---|---|---|
| `setext-golden.json` (v1) | 404002 | 3000 | markdown-it-py 4.3.0, `commonmark` preset |
| `setext-golden-v2.json` (v2) | 404003 | 3000 | markdown-it-py 4.3.0, `commonmark` preset |

The "main" golden inside each fixture is the fold regions of origin/main 85f042dd, which has no Setext handling.

## Regenerate

1. Documents plus oracle (needs `pip install markdown-it-py==4.3.0`):

       python3 gen.py generate setext-golden.json v1
       python3 gen.py generate setext-golden-v2.json v2

2. The main golden: on a checkout of the base commit (85f042dd, or any commit whose Folding.swift has no
   Setext handling), copy `capture-main.swift.txt` to `Tests/CedricCoreTests/SetextCaptureTmp.swift`
   (do not commit it there), then run:

       SETEXT_CAP_IN=$PWD/setext-golden-v2.json SETEXT_CAP_OUT=/tmp/main-capture-v2.json \
         Scripts/test.sh --filter SetextCaptureTmp
       python3 gen.py merge setext-golden-v2.json /tmp/main-capture-v2.json

   Same for v1 with its own file names.

The gate is asymmetric: false positives (a Setext start the oracle lacks) must be 0, fold regions must equal
the main golden wherever the oracle has no Setext heading, and misses are allowed and counted.
