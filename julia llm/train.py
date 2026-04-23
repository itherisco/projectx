#!/usr/bin/env python3
"""
train.py — Character LM with Curriculum Scaling
Phase 1: Context 4→32 chars
Phase 3: Gradient Accumulation for 4GB RAM constraint
"""

import numpy as np
import sys
import os
import json
import argparse

def build_vocab(text):
    chars = sorted(set(text))
    char2id = {c: i for i, c in enumerate(chars)}
    id2char = {i: c for i, c in enumerate(chars)}
    return len(chars), char2id, id2char

def encode(text, char2id):
    return np.array([char2id.get(c, 0) for c in text], dtype=np.int32)

class CharLM:
    """Character-level LM with gradient accumulation support."""
    
    def __init__(self, vocab_size, embed_dim=64, ctx_size=32, hidden=256, lr=0.05, accumulation_steps=1):
        self.vocab_size = vocab_size
        self.embed_dim = embed_dim
        self.ctx_size = ctx_size
        self.lr = lr
        self.accumulation_steps = accumulation_steps
        self.step_counter = 0
        
        # Embedding
        self.embed = np.random.randn(vocab_size, embed_dim) * 0.1
        
        # Hidden: embed * ctx -> hidden
        self.W1 = np.random.randn(hidden, embed_dim * ctx_size) * 0.1
        self.b1 = np.zeros(hidden)
        
        # Output
        self.W2 = np.random.randn(vocab_size, hidden) * 0.1
        self.b2 = np.zeros(vocab_size)
        
        self.hidden = hidden
        
        # Gradient buffers for accumulation (per token ID)
        self.grad_W2_acc = np.zeros_like(self.W2)
        self.grad_b2_acc = np.zeros_like(self.b2)
        self.grad_W1_acc = np.zeros_like(self.W1)
        self.grad_embed_acc = np.zeros((vocab_size, embed_dim))
        self.seen_tokens = set()
    
    def reset_gradients(self):
        self.grad_W2_acc.fill(0)
        self.grad_b2_acc.fill(0)
        self.grad_W1_acc.fill(0)
        self.grad_embed_acc.fill(0)
        self.seen_tokens = set()
    
    def forward(self, ctx_tokens):
        emb = self.embed[ctx_tokens]
        x = emb.flatten()
        h = np.tanh(self.W1 @ x + self.b1)
        logits = self.W2 @ h + self.b2
        return logits, h, x, emb
    
    def backward(self, ctx_tokens, next_token, logits, h, x, emb):
        # Softmax cross-entropy gradients
        probs = np.exp(logits - np.max(logits))
        probs = probs / np.sum(probs)
        
        d_logits = probs.copy()
        d_logits[next_token] -= 1.0
        
        # Output layer gradients
        d_W2 = np.outer(d_logits, h)
        d_b2 = d_logits
        
        # Hidden layer gradients
        d_h = self.W2.T @ d_logits * (1 - h**2)
        
        # First layer gradients
        d_x = self.W1.T @ d_h
        d_embed = d_x.reshape(self.ctx_size, self.embed_dim)
        
        return d_W2, d_b2, d_h, d_embed
    
    def accumulate_gradients(self, ctx_tokens, next_token, logits, h, x, emb):
        d_W2, d_b2, d_h, d_embed = self.backward(ctx_tokens, next_token, logits, h, x, emb)
        
        self.grad_W2_acc += d_W2
        self.grad_b2_acc += d_b2
        self.grad_W1_acc += np.outer(d_h, x)
        
        # Accumulate embedding gradients by token ID (average over positions)
        token_grads = {}
        for i, tok in enumerate(ctx_tokens):
            if tok not in token_grads:
                token_grads[tok] = []
            token_grads[tok].append(d_embed[i])
        
        for tok, grads in token_grads.items():
            self.grad_embed_acc[tok] += np.mean(grads, axis=0)
            self.seen_tokens.add(tok)
    
    def update_weights(self):
        # Apply accumulated gradients divided by accumulation steps
        scale = 1.0 / self.accumulation_steps
        
        self.W2 -= self.lr * self.grad_W2_acc * scale
        self.b2 -= self.lr * self.grad_b2_acc * scale
        self.W1 -= self.lr * self.grad_W1_acc * scale
        
        # Update embeddings for seen tokens
        for tok in self.seen_tokens:
            self.embed[tok] -= self.lr * self.grad_embed_acc[tok] * scale
        
        self.reset_gradients()
    
    def train_step(self, ctx_tokens, next_token):
        logits, h, x, emb = self.forward(ctx_tokens)
        
        # Compute loss
        probs = np.exp(logits - np.max(logits))
        probs = probs / np.sum(probs)
        loss = -np.log(probs[next_token] + 1e-8)
        
        # Accumulate gradients
        self.accumulate_gradients(ctx_tokens, next_token, logits, h, x, emb)
        
        self.step_counter += 1
        
        # Update weights after accumulation_steps
        if self.step_counter % self.accumulation_steps == 0:
            self.update_weights()
        
        return loss
    
    def generate(self, prompt_ids, max_new=50, temp=0.8):
        tokens = list(prompt_ids)
        for _ in range(max_new):
            ctx = tokens[-self.ctx_size:]
            while len(ctx) < self.ctx_size:
                ctx = [0] + ctx
            
            logits, _, _, _ = self.forward(ctx)
            logits = logits / temp
            probs = np.exp(logits - np.max(logits))
            probs = probs / np.sum(probs)
            
            next_id = np.random.choice(self.vocab_size, p=probs)
            tokens.append(next_id)
        return tokens[len(prompt_ids):]

    def get_param_count(self):
        return self.embed.size + self.W1.size + self.W2.size + self.b1.size + self.b2.size

def main():
    parser = argparse.ArgumentParser(description="Train ITHERIS Character LM")
    parser.add_argument("corpus", nargs="?", default="mixed_corpus.txt", help="Training corpus file")
    parser.add_argument("--ctx-size", type=int, default=32, help="Context length (default: 32)")
    parser.add_argument("--embed-dim", type=int, default=64, help="Embedding dimension (default: 64)")
    parser.add_argument("--hidden", type=int, default=256, help="Hidden size (default: 256)")
    parser.add_argument("--lr", type=float, default=0.05, help="Learning rate (default: 0.05)")
    parser.add_argument("--accumulation-steps", type=int, default=1, help="Gradient accumulation steps (default: 1)")
    parser.add_argument("--batches", type=int, default=20000, help="Number of batches (default: 20000)")
    parser.add_argument("--output", type=str, default="itheris_cortex.npz", help="Output model file")
    parser.add_argument("--stage", type=str, default="2", choices=["1", "2", "3"], help="Training stage (1=original, 2=expanded context, 3=full)")
    
    args = parser.parse_args()
    
    script_dir = os.path.dirname(os.path.abspath(__file__))
    corpus_path = os.path.join(script_dir, args.corpus)
    
    if not os.path.exists(corpus_path):
        print(f"Error: Corpus not found at {corpus_path}")
        print("Run generate_system_corpus.py and mix_datasets.py first")
        sys.exit(1)
    
    print(f"Loading: {corpus_path}")
    with open(corpus_path, "r", encoding="utf-8", errors="ignore") as f:
        text = f.read()
    print(f"Chars: {len(text)}")
    
    vocab_size, char2id, id2char = build_vocab(text)
    tokens = encode(text, char2id)
    print(f"Vocab: {vocab_size}")
    
    # Stage-based configuration
    if args.stage == "1":
        ctx_size = 4
        embed_dim = 48
        hidden = 128
        accumulation_steps = 1
    elif args.stage == "2":
        ctx_size = args.ctx_size
        embed_dim = args.embed_dim
        hidden = args.hidden
        accumulation_steps = 1
    else:  # stage 3
        ctx_size = args.ctx_size
        embed_dim = args.embed_dim
        hidden = args.hidden
        accumulation_steps = args.accumulation_steps
    
    print(f"\n=== Stage {args.stage} Configuration ===")
    print(f"Context: {ctx_size}, Embed: {embed_dim}, Hidden: {hidden}")
    print(f"Gradient Accumulation: {accumulation_steps}")
    
    model = CharLM(vocab_size, embed_dim=embed_dim, ctx_size=ctx_size, 
                   hidden=hidden, lr=args.lr, accumulation_steps=accumulation_steps)
    print(f"Parameters: {model.get_param_count():,}")
    
    print("\n=== Training ===")
    losses = []
    
    for batch in range(args.batches):
        idx = np.random.randint(ctx_size, len(tokens) - 1)
        x = tokens[idx-ctx_size:idx]
        y = tokens[idx]
        
        loss = model.train_step(x, y)
        losses.append(loss)
        
        if batch % 500 == 0:
            print(f"  batch={batch:5d} loss={np.mean(losses[-500:]):.4f} (accum={model.step_counter % accumulation_steps})")
    
    print(f"\nFinal loss: {np.mean(losses[-10:]):.4f}")
    
    # Generation samples
    print("\n=== Generation ===")
    for prompt in ["The", "Once", "It", "sudo", "ls -"]:
        p_ids = [char2id.get(c, 0) for c in prompt[:ctx_size]]
        gen = model.generate(p_ids, 40, temp=0.8)
        out = ''.join(id2char.get(i, '?') for i in gen if i in id2char and i < len(id2char))
        print(f"  '{prompt}' → {out}")
    
    # Save model
    np.savez_compressed(args.output, 
                       embed=model.embed,
                       W1=model.W1, b1=model.b1,
                       W2=model.W2, b2=model.b2,
                       config=np.array([vocab_size, model.embed_dim, model.ctx_size, model.hidden]))
    
    with open("vocab.json", "w") as f:
        json.dump({"char2id": {k: int(v) for k, v in char2id.items()}, 
                   "id2char": {str(k): v for k, v in id2char.items()}}, f)
    
    print(f"\n✓ Saved → {args.output} + vocab.json")

if __name__ == "__main__":
    main()