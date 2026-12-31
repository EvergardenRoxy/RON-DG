#!/usr/bin/env python3
"""QR matrix for the in-game pairing screen (byte mode, ECC level L, versions 1-9).

Zero third-party dependencies. Produces the QR payload required by the
DG-LAB APP SOCKET control pairing flow.
"""

# (total_codewords, ec_codewords_per_block, block_count) for ECC level L
_SPEC = {
    1: (26, 7, 1),
    2: (44, 10, 1),
    3: (70, 15, 1),
    4: (100, 20, 1),
    5: (134, 26, 1),
    6: (172, 18, 2),
    7: (196, 20, 2),
    8: (242, 24, 2),
    9: (292, 30, 2),
}

_ALIGN = {
    1: [], 2: [6, 18], 3: [6, 22], 4: [6, 26], 5: [6, 30],
    6: [6, 34], 7: [6, 22, 38], 8: [6, 24, 42], 9: [6, 26, 46],
}


def _gf_mul(a, b):
    r = 0
    while b:
        if b & 1:
            r ^= a
        a <<= 1
        if a & 0x100:
            a ^= 0x11D
        b >>= 1
    return r


def _rs_gen_poly(degree):
    poly = [1]
    for i in range(degree):
        root = 1
        for _ in range(i):
            root = _gf_mul(root, 2)
        nxt = [0] * (len(poly) + 1)
        for j, c in enumerate(poly):
            nxt[j] ^= c
            nxt[j + 1] ^= _gf_mul(c, root)
        poly = nxt
    return poly


def _rs_encode(data, ec_count):
    gen = _rs_gen_poly(ec_count)
    res = list(data) + [0] * ec_count
    for i in range(len(data)):
        coef = res[i]
        if coef:
            for j, g in enumerate(gen):
                res[i + j] ^= _gf_mul(coef, g)
    return res[len(data):]


def _bch_format(data):
    d = data << 10
    for i in range(14, 9, -1):
        if d & (1 << i):
            d ^= 0x537 << (i - 10)
    return ((data << 10) | d) ^ 0x5412


def _bch_version(ver):
    d = ver << 12
    for i in range(17, 11, -1):
        if d & (1 << i):
            d ^= 0x1F25 << (i - 12)
    return (ver << 12) | d


def _mask_fn(mask, r, c):
    if mask == 0:
        return (r + c) % 2 == 0
    if mask == 1:
        return r % 2 == 0
    if mask == 2:
        return c % 3 == 0
    if mask == 3:
        return (r + c) % 3 == 0
    if mask == 4:
        return (r // 2 + c // 3) % 2 == 0
    if mask == 5:
        return (r * c) % 2 + (r * c) % 3 == 0
    if mask == 6:
        return ((r * c) % 2 + (r * c) % 3) % 2 == 0
    return ((r + c) % 2 + (r * c) % 3) % 2 == 0


def _penalty(m):
    n = len(m)
    score = 0
    for r in range(n):
        run = 1
        for c in range(1, n):
            if m[r][c] == m[r][c - 1]:
                run += 1
            else:
                if run >= 5:
                    score += 3 + (run - 5)
                run = 1
        if run >= 5:
            score += 3 + (run - 5)
    for c in range(n):
        run = 1
        for r in range(1, n):
            if m[r][c] == m[r - 1][c]:
                run += 1
            else:
                if run >= 5:
                    score += 3 + (run - 5)
                run = 1
        if run >= 5:
            score += 3 + (run - 5)
    for r in range(n - 1):
        for c in range(n - 1):
            v = m[r][c]
            if v == m[r][c + 1] == m[r + 1][c] == m[r + 1][c + 1]:
                score += 3
    dark = sum(sum(row) for row in m)
    ratio = abs(dark * 100 // (n * n) - 50)
    score += (ratio // 5) * 10
    return score


def make_matrix(text, mask=None):
    """Return QR matrix as list of lists of 0/1 for UTF-8 byte payload."""
    data = text.encode("utf-8")
    ver = None
    for v in sorted(_SPEC):
        total, ec, blocks = _SPEC[v]
        data_cw = total - ec * blocks
        if len(data) <= data_cw - 2:
            ver = v
            break
    if ver is None:
        raise ValueError("payload too long for QR version 9")

    total, ec, blocks = _SPEC[ver]
    data_cw = total - ec * blocks
    per_block = data_cw // blocks

    # Bit stream: mode 0100 (byte), length, bytes, terminator, pad
    bits = "0100" + format(len(data), "08b")
    for b in data:
        bits += format(b, "08b")
    bits += "0" * min(4, data_cw * 8 - len(bits))
    bits += "0" * ((8 - len(bits) % 8) % 8)
    codewords = [int(bits[i:i + 8], 2) for i in range(0, len(bits), 8)]
    while len(codewords) < data_cw:
        codewords.append(0xEC if len(codewords) % 2 == 0 else 0x11)

    data_blocks = [codewords[i * per_block:(i + 1) * per_block] for i in range(blocks)]
    ec_blocks = [_rs_encode(chunk, ec) for chunk in data_blocks]
    final = []
    for i in range(per_block):
        for chunk in data_blocks:
            final.append(chunk[i])
    for i in range(ec):
        for chunk in ec_blocks:
            final.append(chunk[i])

    n = ver * 4 + 17
    mat = [[0] * n for _ in range(n)]
    reserved = [[False] * n for _ in range(n)]

    def set_fn(r, c, val):
        if 0 <= r < n and 0 <= c < n:
            mat[r][c] = val
            reserved[r][c] = True

    def finder(top, left):
        for dr in range(-1, 8):
            for dc in range(-1, 8):
                r, c = top + dr, left + dc
                if not (0 <= r < n and 0 <= c < n):
                    continue
                v = 1 if (0 <= dr <= 6 and 0 <= dc <= 6 and
                          (dr in (0, 6) or dc in (0, 6) or 2 <= dr <= 4 and 2 <= dc <= 4)) else 0
                set_fn(r, c, v)

    finder(0, 0)
    finder(0, n - 7)
    finder(n - 7, 0)

    for i in range(8, n - 8):
        set_fn(6, i, 1 if i % 2 == 0 else 0)
        set_fn(i, 6, 1 if i % 2 == 0 else 0)

    centers = _ALIGN[ver]
    for r in centers:
        for c in centers:
            if (r < 9 and c < 9) or (r < 9 and c > n - 10) or (r > n - 10 and c < 9):
                continue
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    val = 1 if max(abs(dr), abs(dc)) != 1 else 0
                    set_fn(r + dr, c + dc, val)

    set_fn(n - 8, 8, 1)  # dark module

    # Reserve format info regions
    for i in range(9):
        if i != 6:
            reserved[8][i] = True
            reserved[i][8] = True
    for i in range(8):
        reserved[8][n - 1 - i] = True
        reserved[n - 1 - i][8] = True

    if ver >= 7:
        for i in range(18):
            a, b = i // 3, i % 3
            reserved[a][n - 11 + b] = True
            reserved[n - 11 + b][a] = True

    # Place data bits in two-column strips, skipping the timing column 6
    rights = []
    right = n - 1
    while right > 0:
        if right == 6:
            right = 5
        rights.append(right)
        right -= 2

    bit_idx = 0
    upward = True
    for right in rights:
        for step in range(n):
            r = (n - 1 - step) if upward else step
            for c in (right, right - 1):
                if not reserved[r][c]:
                    bit = 0
                    if bit_idx < len(final) * 8:
                        bit = (final[bit_idx // 8] >> (7 - bit_idx % 8)) & 1
                        bit_idx += 1
                    mat[r][c] = bit
        upward = not upward

    def format_positions(mask):
        fmt = _bch_format((1 << 3) | mask)  # ECC L = 01
        out = []
        for i in range(15):
            bit = (fmt >> i) & 1
            if i < 6:
                out.append((i, 8, bit))
            elif i < 8:
                out.append((i + 1, 8, bit))
            else:
                out.append((n - 15 + i, 8, bit))
            if i < 8:
                out.append((8, n - 1 - i, bit))
            elif i < 9:
                out.append((8, 7, bit))
            else:
                out.append((8, 14 - i, bit))
        out.append((n - 8, 8, 1))
        return out

    if ver >= 7:
        vbits = _bch_version(ver)
        for i in range(18):
            a, b = i // 3, i % 3
            bit = (vbits >> i) & 1
            mat[a][n - 11 + b] = bit
            mat[n - 11 + b][a] = bit

    best_mask, best_mat, best_score = 0, None, None
    for m in ([mask] if mask is not None else range(8)):
        cand = [row[:] for row in mat]
        for r in range(n):
            for c in range(n):
                if not reserved[r][c] and _mask_fn(m, r, c):
                    cand[r][c] ^= 1
        for r, c, bit in format_positions(m):
            cand[r][c] = bit
        score = _penalty(cand)
        if best_score is None or score < best_score:
            best_score, best_mask, best_mat = score, m, cand

    return best_mat
