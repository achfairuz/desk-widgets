"""AES-256-GCM in plain Python, for tests only: the "phone" side of the relay, written independently of CryptoKit.
Not constant-time; never use it outside tests."""


def _xtime(a):
    return ((a << 1) ^ 0x1B) & 0xFF if a & 0x80 else a << 1


def _mul8(a, b):
    r = 0
    while b:
        if b & 1:
            r ^= a
        a, b = _xtime(a), b >> 1
    return r


def _sbox():
    inv = [0] * 256
    for a in range(1, 256):
        inv[a] = next(b for b in range(1, 256) if _mul8(a, b) == 1)
    rot = lambda x, n: ((x << n) | (x >> (8 - n))) & 0xFF
    return [x ^ rot(x, 1) ^ rot(x, 2) ^ rot(x, 3) ^ rot(x, 4) ^ 0x63 for x in inv]


_S = _sbox()


def _expand(key):
    w = [list(key[i:i + 4]) for i in range(0, 32, 4)]
    rcon = 1
    for i in range(8, 60):
        t = list(w[i - 1])
        if i % 8 == 0:
            t = [_S[x] for x in t[1:] + t[:1]]
            t[0] ^= rcon
            rcon = _xtime(rcon)
        elif i % 8 == 4:
            t = [_S[x] for x in t]
        w.append([a ^ b for a, b in zip(w[i - 8], t)])
    return [sum(w[i:i + 4], []) for i in range(0, 60, 4)]


def _block(rk, block):
    s = [a ^ b for a, b in zip(block, rk[0])]
    for r in range(1, 15):
        s = [_S[s[(i + 4 * (i % 4)) % 16]] for i in range(16)]       # SubBytes + ShiftRows
        if r != 14:
            m = []
            for c in range(0, 16, 4):
                a = s[c:c + 4]
                for i in range(4):
                    m.append(_xtime(a[i]) ^ _xtime(a[(i + 1) % 4]) ^ a[(i + 1) % 4] ^ a[(i + 2) % 4] ^ a[(i + 3) % 4])
            s = m
        s = [a ^ b for a, b in zip(s, rk[r])]
    return bytes(s)


def _ghash(h, data):
    y = 0
    for i in range(0, len(data), 16):
        x = y ^ int.from_bytes(data[i:i + 16].ljust(16, b"\0"), "big")
        z, v = 0, h
        for bit in range(127, -1, -1):
            if (x >> bit) & 1:
                z ^= v
            v = (v >> 1) ^ (0xE1 << 120) if v & 1 else v >> 1
        y = z
    return y


def _crypt(rk, nonce, data):
    out = bytearray()
    for n, i in enumerate(range(0, len(data), 16)):
        stream = _block(rk, nonce + (n + 2).to_bytes(4, "big"))
        out += bytes(a ^ b for a, b in zip(data[i:i + 16], stream))
    return bytes(out)


def _tag(rk, nonce, aad, cipher):
    h = int.from_bytes(_block(rk, bytes(16)), "big")
    pad = lambda b: b + bytes(-len(b) % 16)
    s = _ghash(h, pad(aad) + pad(cipher) + (8 * len(aad)).to_bytes(8, "big") + (8 * len(cipher)).to_bytes(8, "big"))
    e = int.from_bytes(_block(rk, nonce + b"\0\0\0\1"), "big")
    return (s ^ e).to_bytes(16, "big")


def seal(key, nonce, plain, aad):
    """ciphertext + 16-byte tag."""
    rk = _expand(key)
    c = _crypt(rk, nonce, plain)
    return c + _tag(rk, nonce, aad, c)


def open_(key, nonce, sealed, aad):
    rk = _expand(key)
    c, tag = sealed[:-16], sealed[-16:]
    if _tag(rk, nonce, aad, c) != tag:
        raise ValueError("bad tag")
    return _crypt(rk, nonce, c)
