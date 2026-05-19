#!/usr/bin/env python3
"""Phase 3 Data Corpus Preparation Pipeline."""

import json
import os
import re
from pathlib import Path

try:
    import tiktoken
    ENCODER = tiktoken.get_encoding("cl100k_base")
except ImportError:
    ENCODER = None

RAW_CORPUS_DIR = Path(__file__).parent / "assets" / "raw_corpus"
OUTPUT_FILE = Path.home() / ".itheris" / "run" / "synaptic_corpus.json"
WINDOW_SIZE = 512
SLIDE_SIZE = 256


def normalize_text(text: str) -> str:
    """Remove HTML tags, clean whitespace, ensure UTF-8."""
    text = re.sub(r'<[^>]+>', ' ', text)
    text = re.sub(r'\s+', ' ', text)
    text = text.strip()
    return text


def count_tokens(text: str) -> int:
    """Count tokens using tiktoken or fallback to word count."""
    if ENCODER:
        return len(ENCODER.encode(text))
    return len(text.split())


def chunk_text(text: str, max_tokens: int = WINDOW_SIZE, slide: int = SLIDE_SIZE) -> list:
    """Split text into sliding windows of max_tokens."""
    words = text.split()
    chunks = []
    i = 0
    while i < len(words):
        chunk_words = words[i:i + max_tokens]
        chunks.append(' '.join(chunk_words))
        i += slide
    return chunks


def detect_domain(filepath: Path) -> str:
    """Detect domain from file content or name."""
    name = filepath.stem.lower()
    if 'cyber' in name or 'security' in name or 'threat' in name:
        return 'cybersecurity'
    return 'general'


def main():
    corpus = []
    file_count = 0
    chunk_count = 0

    for ext in ['*.txt', '*.md', '*.json']:
        for filepath in RAW_CORPUS_DIR.glob(ext):
            file_count += 1
            with open(filepath, 'r', encoding='utf-8') as f:
                content = f.read()

            if filepath.suffix == '.json':
                try:
                    data = json.loads(content)
                    content = json.dumps(data, indent=2)
                except json.JSONDecodeError:
                    pass

            normalized = normalize_text(content)
            chunks = chunk_text(normalized)

            for i, chunk in enumerate(chunks):
                if count_tokens(chunk) >= 50:
                    corpus.append({
                        "domain": detect_domain(filepath),
                        "input": chunk,
                        "target": ""
                    })
                    chunk_count += 1

    os.makedirs(OUTPUT_FILE.parent, exist_ok=True)
    with open(OUTPUT_FILE, 'w', encoding='utf-8') as f:
        json.dump(corpus, f, indent=2)

    file_size = OUTPUT_FILE.stat().st_size
    print(f"Files processed: {file_count}")
    print(f"Chunks created: {chunk_count}")
    print(f"Output file size: {file_size} bytes")


if __name__ == "__main__":
    main()