#!/usr/bin/env python3
"""
mix_datasets.py — Mix TinyStories with system command corpus for Phase 2 training
50% TinyStories + 50% System Commands = mixed_corpus.txt
"""

import random
import os
import sys

def load_file(filepath):
    with open(filepath, "r", encoding="utf-8", errors="ignore") as f:
        lines = [line.strip() for line in f if line.strip()]
    return lines

def main():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    
    tiny_stories_path = os.path.join(script_dir, "TinyStories-valid.txt")
    system_corpus_path = os.path.join(script_dir, "system_corpus.txt")
    output_path = os.path.join(script_dir, "mixed_corpus.txt")
    
    print("Loading datasets...")
    
    if not os.path.exists(tiny_stories_path):
        print(f"Error: TinyStories not found at {tiny_stories_path}")
        sys.exit(1)
    
    if not os.path.exists(system_corpus_path):
        print(f"Error: System corpus not found at {system_corpus_path}")
        print("Run generate_system_corpus.py first")
        sys.exit(1)
    
    tiny_stories = load_file(tiny_stories_path)
    system_corpus = load_file(system_corpus_path)
    
    print(f"TinyStories: {len(tiny_stories)} lines")
    print(f"System Corpus: {len(system_corpus)} lines")
    
    target_system_count = len(tiny_stories)
    
    if len(system_corpus) > target_system_count:
        system_corpus = random.sample(system_corpus, target_system_count)
    elif len(system_corpus) < target_system_count:
        repeats = (target_system_count // len(system_corpus)) + 1
        system_corpus = (system_corpus * repeats)[:target_system_count]
    
    mixed = []
    for ts, sc in zip(tiny_stories, system_corpus):
        mixed.append(ts)
        mixed.append(sc)
    
    random.shuffle(mixed)
    
    with open(output_path, "w") as f:
        for line in mixed:
            f.write(line + "\n")
    
    print(f"\nMixed corpus: {len(mixed)} lines (50% each)")
    print(f"Saved to: {output_path}")

if __name__ == "__main__":
    main()