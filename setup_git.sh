#!/bin/bash
# Run inside the project folder. Replace YOUR_USERNAME first.
git init -b main
git add .
git commit -m "Milestone 1: requirements, ER diagram v1, normalization"
git remote add origin https://github.com/musabalperenbasol/event-ticketing-db.git
git push -u origin main
git tag m1
git push origin m1
