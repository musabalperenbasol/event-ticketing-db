#!/bin/bash
# Run INSIDE your existing repo folder after copying the new files over the old ones.
set -e
git rm -f --ignore-unmatch docs/er-diagram-v1.md        # old file, replaced by docs/ER.pdf
git add -A
git commit -m "M1: S4 requirements and BR1-BR12, ER diagram v1, B2 and B3 normalization"
git push origin main
git tag -f m1                                           # move m1 to the new commit
git push -f origin m1
git log --oneline -n 5
git show-ref --tags
