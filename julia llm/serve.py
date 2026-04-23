#!/usr/bin/env python3
"""
serve.py — Python Inference Server for NanoLLM
Works with NumPy-trained models from train.py

Usage:
    python serve.py                    (default socket: /tmp/nanoLLM.sock)
    python serve.py /custom/socket.sock

Protocol (matches Julia serve.jl):
    - Receives: [seq_len as u32] + [seq_len token IDs as i32]
    - Sends:    [vocab_size as u32] + [vocab_size logits as f32]
"""

import numpy as np
import struct
import socket
import os
import json
import sys

DEFAULT_SOCKET = "/tmp/nanoLLM.sock"
DEFAULT_MODEL = "itheris_cortex.npz"
DEFAULT_VOCAB = "vocab.json"

class NanoLLM:
    """Inference-only model."""
    
    def __init__(self, model_path, vocab_path):
        # Load model
        data = np.load(model_path)
        self.embed = data['embed']
        self.W1 = data['W1']
        self.b1 = data['b1']
        self.W2 = data['W2']
        self.b2 = data['b2']
        config = data['config']
        
        self.vocab_size = int(config[0])
        self.embed_dim = int(config[1])
        self.ctx_size = int(config[2])
        self.hidden = int(config[3])
        
        # Load vocab
        with open(vocab_path, 'r') as f:
            vocab = json.load(f)
            # Keys are already strings in JSON
            self.char2id = {ord(k): v for k, v in vocab['char2id'].items()}
            self.id2char = {int(k): v for k, v in vocab['id2char'].items()}
    
    def forward(self, token_ids):
        """Forward pass - predict logits for last token."""
        ctx = token_ids[-self.ctx_size:]
        while len(ctx) < self.ctx_size:
            ctx = [0] + ctx
        
        emb = self.embed[ctx]
        x = emb.flatten()
        
        h = np.tanh(self.W1 @ x + self.b1)
        logits = self.W2 @ h + self.b2
        
        return logits.astype(np.float32)
    
    def infer(self, token_ids):
        """Inference: given context, return logits for next token."""
        return self.forward(token_ids)


def handle_connection(conn, model):
    """Handle a single client connection."""
    requests = 0
    try:
        while True:
            # Read header: 4 bytes = seq_len
            hdr = conn.recv(4)
            if len(hdr) < 4:
                break
            
            seq_len = struct.unpack("<I", hdr)[0]
            
            if seq_len == 0 or seq_len > 2048:
                break
            
            # Read body: seq_len * 4 bytes = token IDs
            body = conn.recv(seq_len * 4)
            if len(body) < seq_len * 4:
                break
            
            token_ids = list(struct.unpack(f"<{seq_len}i", body))
            
            # Inference
            logits = model.infer(token_ids)
            
            # Send response
            # 4 bytes: vocab_size
            conn.send(struct.pack("<I", model.vocab_size))
            # vocab_size * 4 bytes: logits
            conn.send(logits.tobytes())
            
            requests += 1
            print(f"  req={requests} seq={seq_len}")
            
    except Exception as e:
        print(f"Error: {e}")
    finally:
        conn.close()
        print(f"Connection closed after {requests} requests.")


def start_server(socket_path, model_path, vocab_path):
    """Start the inference server."""
    print(f"Loading model from: {model_path}")
    model = NanoLLM(model_path, vocab_path)
    print(f"Model loaded — vocab={model.vocab_size}, embed={model.embed_dim}, ctx={model.ctx_size}")
    
    # Clean up stale socket
    if os.path.exists(socket_path):
        os.remove(socket_path)
    
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(socket_path)
    server.listen(1)
    
    print(f"\n══ NanoLLM IPC Server ══")
    print(f"Socket : {socket_path}")
    print(f"Ready  : waiting for client...\n")
    
    try:
        while True:
            conn, _ = server.accept()
            print("Client connected.")
            handle_connection(conn, model)
    except KeyboardInterrupt:
        print("\nShutting down...")
    finally:
        server.close()
        if os.path.exists(socket_path):
            os.remove(socket_path)


def main():
    socket_path = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_SOCKET
    model_path = sys.argv[2] if len(sys.argv) > 2 else DEFAULT_MODEL
    vocab_path = sys.argv[3] if len(sys.argv) > 3 else DEFAULT_VOCAB
    
    if not os.path.exists(model_path):
        print(f"ERROR: Model not found: {model_path}")
        print("Run training first: python train.py TinyStories-valid.txt")
        sys.exit(1)
    
    start_server(socket_path, model_path, vocab_path)

if __name__ == "__main__":
    main()