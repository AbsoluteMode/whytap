"""Fit the small spelling chooser on groups emitted by ranker/main.swift."""
import argparse
from pathlib import Path
import struct

import numpy as np

WIDTH = 44
HIDDEN = 48
EPOCHS = 14
BATCH = 256


def training_data(path):
    rows = np.fromfile(path, dtype="<f4").reshape(-1, WIDTH + 3)
    group = rows[:, 0].astype(np.int64)
    starts = np.r_[0, np.flatnonzero(np.diff(group)) + 1, len(group)]
    if (len(starts) < BATCH or not np.all(np.isfinite(rows))
            or not np.all(np.add.reduceat(rows[:, 1], starts[:-1]) == 1)
            or not np.array_equal(group[starts[:-1]], np.arange(len(starts) - 1))):
        raise ValueError("Unexpected candidate groups")
    x = np.ascontiguousarray(rows[:, 3:])
    return x, rows[:, 1], rows[:, 2], starts


def train(path):
    x, y, weight, starts = training_data(path)
    mean, scale = x.mean(axis=0, dtype=np.float64), x.std(axis=0, dtype=np.float64) + 1e-3
    mean, scale = mean.astype(np.float32), scale.astype(np.float32)
    x = np.clip((x - mean) / scale, -6, 6)
    rng = np.random.default_rng(1)

    def matrix(inputs, outputs, std=None):
        return rng.normal(0, std or 1 / np.sqrt(inputs), (inputs, outputs)).astype(np.float32)

    w1, w2, w3 = matrix(WIDTH, HIDDEN), matrix(HIDDEN, HIDDEN), matrix(HIDDEN, 1, 0.1)
    b1, b2, b3 = [np.zeros(w.shape[1], dtype=np.float32) for w in (w1, w2, w3)]
    params = [w1, b1, w2, b2, w3, b3]
    momentum = [np.zeros_like(p) for p in params]
    variance = [np.zeros_like(p) for p in params]
    groups = np.arange(len(starts) - 1)
    print(path.name, len(groups), "groups", len(x), "rows", flush=True)
    step = 0
    for epoch in range(EPOCHS):
        rng.shuffle(groups)
        lr = 0.0015 * (1 + np.cos(np.pi * epoch / EPOCHS)) + 0.0001
        for i in range(0, len(groups), BATCH):
            batch = groups[i:i + BATCH]
            lengths = starts[batch + 1] - starts[batch]
            offsets = np.r_[0, np.cumsum(lengths)[:-1]]
            ids = np.repeat(starts[batch] - offsets, lengths) + np.arange(lengths.sum())
            owners = np.repeat(np.arange(len(batch)), lengths)
            inputs = x[ids]
            a = np.tanh(inputs @ w1 + b1)
            b = np.tanh(a @ w2 + b2)
            logits = (b @ w3 + b3)[:, 0]
            # One softmax per candidate list. The first row is "keep".
            exp = np.exp(logits - np.maximum.reduceat(logits, offsets)[owners])
            prob = exp / np.add.reduceat(exp, offsets)[owners]
            error = ((prob - y[ids]) * weight[ids] / len(batch))[:, None]
            gb = error @ w3.T * (1 - b * b)
            ga = gb @ w2.T * (1 - a * a)
            grads = [inputs.T @ ga, ga.sum(0), a.T @ gb, gb.sum(0), b.T @ error, error.sum(0)]
            step += 1
            for p, grad, m, v in zip(params, grads, momentum, variance):
                grad += 1e-5 * p
                m[:] = 0.9 * m + 0.1 * grad
                v[:] = 0.999 * v + 0.001 * grad * grad
                p -= lr * (m / (1 - 0.9 ** step)) / (np.sqrt(v / (1 - 0.999 ** step)) + 1e-8)
    return [mean, scale, *params]


def pack(language, params):
    payload = b"".join(p.T.astype("<f4").tobytes() for p in params)
    checksum = 2166136261
    for byte in payload:
        checksum = ((checksum ^ byte) * 16777619) & 0xFFFFFFFF
    return struct.pack("<4sI", b"WRE1" if language == "en" else b"WRR1", checksum) + payload


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("language", choices=("ru", "en"))
    args = parser.parse_args()
    weights = train(args.directory / f"{args.language}.bin")
    (args.directory / f"{args.language}.ranker").write_bytes(pack(args.language, weights))
