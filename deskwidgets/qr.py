"""A small QR Code encoder (stdlib only) for `deskctl mobile pair`: byte mode, error correction L, versions 1-9
(up to 230 bytes — enough for the pairing link). `matrix(text)` → list of rows of booleans (True = dark), or None
when the text is too long; `terminal(text)` → lines to print (light-on-dark terminals scan fine: the code is drawn
dark on a white block)."""

# version: (data codewords per block, blocks, error correction codewords per block)
_VERSIONS = {1: (19, 1, 7), 2: (34, 1, 10), 3: (55, 1, 15), 4: (80, 1, 20), 5: (108, 1, 26), 6: (68, 2, 18),
             7: (78, 2, 20), 8: (97, 2, 24), 9: (116, 2, 30)}
# alignment pattern centres of versions 7-9 (below 7 there is a single pattern near the bottom-right corner)
_ALIGN = {7: (6, 22, 38), 8: (6, 24, 42), 9: (6, 26, 46)}

_EXP = [0] * 512
_LOG = [0] * 256
_x = 1
for _i in range(255):
    _EXP[_i] = _x
    _LOG[_x] = _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    _EXP[_i] = _EXP[_i - 255]


def _mul(a, b):
    return 0 if a == 0 or b == 0 else _EXP[_LOG[a] + _LOG[b]]


def _rs(data, n):
    """n Reed-Solomon error correction codewords for `data`."""
    gen = [1]                # generator polynomial, highest degree first (gen[0] == 1)
    for i in range(n):
        nxt = [0] * (len(gen) + 1)
        for j, c in enumerate(gen):
            nxt[j] ^= c
            nxt[j + 1] ^= _mul(c, _EXP[i])
        gen = nxt
    rem = [0] * n
    for b in data:
        f = b ^ rem[0]
        rem = rem[1:] + [0]
        for j in range(n):
            rem[j] ^= _mul(gen[j + 1], f)
    return rem


def _codewords(data, version):
    per, blocks, ec = _VERSIONS[version]
    total = per * blocks
    bits = [0, 1, 0, 0] + [(len(data) >> i) & 1 for i in range(7, -1, -1)]
    for b in data:
        bits += [(b >> i) & 1 for i in range(7, -1, -1)]
    bits += [0] * min(4, total * 8 - len(bits))
    bits += [0] * (-len(bits) % 8)
    cw = [int("".join(map(str, bits[i:i + 8])), 2) for i in range(0, len(bits), 8)]
    pad = (0xEC, 0x11)
    cw += [pad[i % 2] for i in range(total - len(cw))]
    parts = [cw[i * per:(i + 1) * per] for i in range(blocks)]
    ecs = [_rs(p, ec) for p in parts]
    return [p[i] for i in range(per) for p in parts] + [e[i] for i in range(ec) for e in ecs]


_MASKS = [lambda x, y: (x + y) % 2 == 0, lambda x, y: y % 2 == 0, lambda x, y: x % 3 == 0,
          lambda x, y: (x + y) % 3 == 0, lambda x, y: (x // 3 + y // 2) % 2 == 0,
          lambda x, y: x * y % 2 + x * y % 3 == 0, lambda x, y: (x * y % 2 + x * y % 3) % 2 == 0,
          lambda x, y: ((x + y) % 2 + x * y % 3) % 2 == 0]


def _penalty(m):
    n = len(m)
    p = 0
    for rows in (m, [list(col) for col in zip(*m)]):
        for row in rows:
            run = 1
            for i in range(1, n):
                if row[i] == row[i - 1]:
                    run += 1
                else:
                    p += run - 2 if run >= 5 else 0
                    run = 1
            p += run - 2 if run >= 5 else 0
    for y in range(n - 1):
        for x in range(n - 1):
            if m[y][x] == m[y][x + 1] == m[y + 1][x] == m[y + 1][x + 1]:
                p += 3
    dark = sum(sum(1 for v in row if v) for row in m)
    return p + abs(dark * 20 // (n * n) - 10) * 10


def matrix(text):
    data = text.encode("utf-8") if isinstance(text, str) else bytes(text)
    version = next((v for v in sorted(_VERSIONS) if len(data) <= _VERSIONS[v][0] * _VERSIONS[v][1] - 2), None)
    if version is None:
        return None
    n = 17 + 4 * version
    mod = [[False] * n for _ in range(n)]
    fun = [[False] * n for _ in range(n)]

    def put(x, y, dark):
        if 0 <= x < n and 0 <= y < n:
            mod[y][x] = bool(dark)
            fun[y][x] = True
    for i in range(n):
        put(6, i, i % 2 == 0)
        put(i, 6, i % 2 == 0)
    for cx, cy in ((3, 3), (n - 4, 3), (3, n - 4)):
        for dy in range(-4, 5):
            for dx in range(-4, 5):
                d = max(abs(dx), abs(dy))
                put(cx + dx, cy + dy, d != 2 and d != 4)
    if version >= 2:
        pos = _ALIGN.get(version) or (6, 4 * version + 10)
        for cx in pos:
            for cy in pos:
                if (cx, cy) in ((pos[0], pos[0]), (pos[0], pos[-1]), (pos[-1], pos[0])):
                    continue                     # under a finder pattern
                for dy in range(-2, 3):
                    for dx in range(-2, 3):
                        put(cx + dx, cy + dy, max(abs(dx), abs(dy)) != 1)
    if version >= 7:                             # version information, two copies
        rem = version
        for _ in range(12):
            rem = (rem << 1) ^ ((rem >> 11) * 0x1F25)
        bits = (version << 12) | rem
        for i in range(18):
            a, b = n - 11 + i % 3, i // 3
            put(a, b, (bits >> i) & 1)
            put(b, a, (bits >> i) & 1)

    def put_format(mask):
        d = (1 << 3) | mask                      # error correction level L = 01
        rem = d
        for _ in range(10):
            rem = (rem << 1) ^ ((rem >> 9) * 0x537)
        bits = ((d << 10) | rem) ^ 0x5412
        b = lambda i: (bits >> i) & 1
        for i in range(6):
            put(8, i, b(i))
        put(8, 7, b(6))
        put(8, 8, b(7))
        put(7, 8, b(8))
        for i in range(9, 15):
            put(14 - i, 8, b(i))
        for i in range(8):
            put(n - 1 - i, 8, b(i))
        for i in range(8, 15):
            put(8, n - 15 + i, b(i))
        put(8, n - 8, True)
    put_format(0)                                # reserves the format area
    cw = _codewords(data, version)
    i, right = 0, n - 1
    while right >= 1:
        if right == 6:
            right = 5
        for vert in range(n):
            for j in range(2):
                x = right - j
                y = n - 1 - vert if ((right + 1) & 2) == 0 else vert
                if not fun[y][x] and i < len(cw) * 8:
                    mod[y][x] = bool((cw[i >> 3] >> (7 - (i & 7))) & 1)
                    i += 1
        right -= 2
    base = [row[:] for row in mod]
    best = None
    for k, f in enumerate(_MASKS):
        mod = [[base[y][x] ^ (f(x, y) and not fun[y][x]) for x in range(n)] for y in range(n)]
        put_format(k)
        p = _penalty(mod)
        if best is None or p < best[0]:
            best = (p, [row[:] for row in mod])
    return best[1]


def terminal(text, quiet=2):
    """The code as text lines (two module rows per line), or [] when the text does not fit."""
    m = matrix(text)
    if m is None:
        return []
    n = len(m) + 2 * quiet
    g = [[False] * n for _ in range(quiet)] + [[False] * quiet + row + [False] * quiet for row in m] + \
        [[False] * n for _ in range(quiet)]
    if len(g) % 2:
        g.append([False] * n)
    chars = {(False, False): "█", (False, True): "▀", (True, False): "▄", (True, True): " "}
    return ["".join(chars[(g[y][x], g[y + 1][x])] for x in range(n)) for y in range(0, len(g), 2)]
