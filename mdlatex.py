import html as _html, re

_GREEK = ("alpha α beta β gamma γ delta δ epsilon ε varepsilon ε zeta ζ eta η theta θ vartheta ϑ iota ι "
          "kappa κ lambda λ mu μ nu ν xi ξ pi π varpi ϖ rho ρ varrho ϱ sigma σ varsigma ς tau τ upsilon υ "
          "phi φ varphi φ chi χ psi ψ omega ω Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ "
          "Upsilon Υ Phi Φ Psi Ψ Omega Ω")
TEX_SYM = dict(zip(*[iter(_GREEK.split())] * 2))
TEX_LETTERS = set(TEX_SYM)
TEX_SYM.update({
    "cdot": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓", "ast": "∗", "star": "⋆", "circ": "∘",
    "bullet": "•", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠", "approx": "≈",
    "sim": "∼", "simeq": "≃", "cong": "≅", "equiv": "≡", "propto": "∝", "ll": "≪", "gg": "≫",
    "infty": "∞", "partial": "∂", "nabla": "∇", "sum": "∑", "prod": "∏", "int": "∫", "oint": "∮",
    "lim": "lim", "log": "log", "ln": "ln", "exp": "exp", "sin": "sin", "cos": "cos", "tan": "tan",
    "max": "max", "min": "min", "det": "det", "to": "→", "rightarrow": "→", "longrightarrow": "⟶",
    "leftarrow": "←", "gets": "←", "Rightarrow": "⇒", "implies": "⇒", "Leftarrow": "⇐",
    "leftrightarrow": "↔", "Leftrightarrow": "⇔", "iff": "⇔", "rightleftharpoons": "⇌",
    "uparrow": "↑", "downarrow": "↓", "mapsto": "↦", "degree": "°", "ldots": "…", "dots": "…",
    "cdots": "⋯", "vdots": "⋮", "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆",
    "supset": "⊃", "cup": "∪", "cap": "∩", "setminus": "∖", "forall": "∀", "exists": "∃", "neg": "¬",
    "lnot": "¬", "land": "∧", "wedge": "∧", "lor": "∨", "vee": "∨", "emptyset": "∅", "varnothing": "∅",
    "angle": "∠", "perp": "⊥", "parallel": "∥", "prime": "′", "hbar": "ℏ", "ell": "ℓ", "Re": "ℜ",
    "Im": "ℑ", "aleph": "ℵ", "therefore": "∴", "because": "∵", "mid": "∣", "langle": "⟨", "rangle": "⟩",
    "lceil": "⌈", "rceil": "⌉", "lfloor": "⌊", "rfloor": "⌋", "checkmark": "✓", "quad": "\u2003",
    "qquad": "\u2003\u2003", ",": "\u2009", ":": "\u2005", ";": "\u2004", ">": "\u2005", "!": "",
    " ": " ", "{": "{", "}": "}", "%": "%", "$": "$", "&": "&", "#": "#", "_": "_", "|": "‖",
})
TEX_DROP = {"left", "right", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "middle",
            "displaystyle", "textstyle", "limits", "nolimits"}
TEX_TEXT = {"text", "textrm", "textnormal", "mbox", "textup"}
TEX_PLAIN = {"mathrm", "operatorname", "mathsf", "mathtt", "texttt", "mathcal", "mathfrak", "mathscr"}
TEX_BOLD = {"mathbf", "textbf", "boldsymbol", "bm"}
TEX_ITALIC = {"mathit", "textit", "emph"}
TEX_ACCENT = {"bar": "\u0304", "overline": "\u0305", "hat": "\u0302", "widehat": "\u0302", "tilde": "\u0303",
              "widetilde": "\u0303", "vec": "\u20d7", "dot": "\u0307", "ddot": "\u0308"}
TEX_BB = dict(zip("RNZQC", "ℝℕℤℚℂ"))
_SUP = dict(zip("0123456789+-−=()nixyabcdefghjklmoprstuvwzT",
                "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁻⁼⁽⁾ⁿⁱˣʸᵃᵇᶜᵈᵉᶠᵍʰʲᵏˡᵐᵒᵖʳˢᵗᵘᵛʷᶻᵀ"))
_SUB = dict(zip("0123456789+-−=()aeoxhklmnpstijruv",
                "₀₁₂₃₄₅₆₇₈₉₊₋₋₌₍₎ₐₑₒₓₕₖₗₘₙₚₛₜᵢⱼᵣᵤᵥ"))


def tex_esc(s):
    return _html.escape(s, quote=False)


def tex_strip(h):
    return _html.unescape(re.sub(r"<[^>]+>", "", h))


def tex_close(s, i):
    depth = 0
    while i < len(s):
        if s[i] == "\\":
            i += 2
            continue
        if s[i] == "{":
            depth += 1
        elif s[i] == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return len(s)


def tex_cmd(s, i):
    j = i + 1
    if j < len(s) and s[j].isalpha():
        while j < len(s) and s[j].isalpha():
            j += 1
        return s[i + 1:j], j
    return s[i + 1:j + 1], j + 1


def tex_raw(s, i):
    while i < len(s) and s[i] == " ":
        i += 1
    if i >= len(s):
        return "", i
    if s[i] == "{":
        j = tex_close(s, i)
        return s[i + 1:j], j + 1
    if s[i] == "\\":
        _, j = tex_cmd(s, i)
        return s[i:j], j
    return s[i], i + 1


def tex_arg(s, i):
    raw, i = tex_raw(s, i)
    return tex_conv(raw), i


def tex_opt(s, i):
    j = i
    while j < len(s) and s[j] == " ":
        j += 1
    if j < len(s) and s[j] == "[":
        k = s.find("]", j)
        if k > 0:
            return s[j + 1:k], k + 1
    return None, i


def tex_wrap(h):
    return h if re.fullmatch(r"[\w.,′°∞]+", tex_strip(h)) else f"({h})"


def tex_ce(raw):
    s = raw.replace("<=>", "⇌").replace("<->", "↔").replace("->", "→").replace("<-", "←")
    out = tex_esc(s)
    out = re.sub(r"\^\{?(\d*[+\-])\}?", lambda m: "<sup>" + m.group(1).replace("-", "−") + "</sup>", out)
    out = re.sub(r"(?<=[A-Za-z)\]])(\d+)", r"<sub>\1</sub>", out)
    return re.sub(r"(?<=[A-Za-z)\]])([+\-])(?=\s|$)", lambda m: "<sup>" + m.group(1).replace("-", "−") + "</sup>", out)


def tex_command(name, s, i):
    if name in TEX_DROP:
        return "", i
    if name in ("begin", "end"):
        return "", tex_raw(s, i)[1]
    if name == "\\":
        return "<br>", i
    if name in TEX_TEXT:
        raw, i = tex_raw(s, i)
        return tex_esc(raw), i
    if name in TEX_PLAIN:
        return tex_arg(s, i)
    if name in TEX_BOLD or name in TEX_ITALIC:
        h, i = tex_arg(s, i)
        tag = "b" if name in TEX_BOLD else "i"
        return f"<{tag}>{h}</{tag}>", i
    if name == "mathbb":
        raw, i = tex_raw(s, i)
        return tex_esc("".join(TEX_BB.get(ch, ch) for ch in raw)), i
    if name in ("frac", "dfrac", "tfrac", "cfrac"):
        a, i = tex_arg(s, i)
        b, i = tex_arg(s, i)
        return f"{tex_wrap(a)}/{tex_wrap(b)}", i
    if name == "binom":
        a, i = tex_arg(s, i)
        b, i = tex_arg(s, i)
        return f"C({a}, {b})", i
    if name == "sqrt":
        n, i = tex_opt(s, i)
        x, i = tex_arg(s, i)
        root = {"3": "∛", "4": "∜"}.get(n) or (f"<sup>{tex_conv(n)}</sup>√" if n else "√")
        return root + (x if len(tex_strip(x)) == 1 else f"({x})"), i
    if name in TEX_ACCENT:
        h, i = tex_arg(s, i)
        mark, p = TEX_ACCENT[name], tex_strip(h)
        if "<" not in h and (len(p) == 1 or name == "overline"):
            return tex_esc("".join(ch + mark for ch in p)), i
        return h + mark, i
    if name in ("overset", "stackrel", "underset"):
        a, i = tex_arg(s, i)
        b, i = tex_arg(s, i)
        tag = "sub" if name == "underset" else "sup"
        return f"{b}<{tag}>{a}</{tag}>", i
    if name in ("xrightarrow", "xleftarrow"):
        _, i = tex_opt(s, i)
        a, i = tex_arg(s, i)
        return ("→" if name == "xrightarrow" else "←") + (f"<sup>{a}</sup>" if a else ""), i
    if name in ("ce", "pu"):
        raw, i = tex_raw(s, i)
        return tex_ce(raw), i
    if name == "not":
        h, i = tex_arg(s, i)
        return h + "\u0338", i
    if name in TEX_SYM:
        return tex_esc(TEX_SYM[name]), i
    return tex_esc(name), i


def tex_conv(s):
    out, i = [], 0
    while i < len(s):
        c = s[i]
        if c == "\\":
            name, i = tex_cmd(s, i)
            h, i = tex_command(name, s, i)
            out.append(h)
            # LaTeX'te harf komutundan sonraki boşluk görünmez: \Delta x -> Δx
            j = i
            while j < len(s) and s[j] == " ":
                j += 1
            if name in TEX_LETTERS and j < len(s) and s[j].isalnum():
                i = j
        elif c in "^_":
            h, i = tex_arg(s, i + 1)
            if c == "^" and tex_strip(h) in ("∘", "°"):
                out.append("°")
            elif c == "^" and tex_strip(h) == "′":
                out.append("′")
            else:
                tag = "sup" if c == "^" else "sub"
                out.append(f"<{tag}>{h}</{tag}>")
        elif c == "{":
            j = tex_close(s, i)
            out.append(tex_conv(s[i + 1:j]))
            i = j + 1
        elif c == "}":
            i += 1
        else:
            out.append({"~": "\u00a0", "&": " ", "-": "−", "'": "′", "\n": " "}.get(c) or tex_esc(c))
            i += 1
    return re.sub(r" {2,}", " ", "".join(out)).strip()


def tex_script(tag, s):
    table = _SUP if tag == "sup" else _SUB
    if s and all(ch in table for ch in s):
        return "".join(table[ch] for ch in s)
    mark = "^" if tag == "sup" else "_"
    return mark + s if len(s) == 1 else f"{mark}({s})"


def tex_plain(h):
    h = h.replace("<br>", "\n")
    prev = None
    while prev != h:
        prev = h
        h = re.sub(r"<(sup|sub)>([^<]*)</\1>",
                   lambda m: tex_esc(tex_script(m.group(1), _html.unescape(m.group(2)))), h)
    return tex_strip(h)


TEX_MATH = []


def tex_store(latex, block):
    TEX_MATH.append(tex_conv(latex.strip()))
    return f"MDMATH{'B' if block else 'I'}{len(TEX_MATH) - 1}Z"


def prepare(text):
    """LaTeX formüllerini ($…$, \\(…\\), \\[…\\], $$…$$) yer tutuculara çevirir; kod bölümlerine dokunmaz."""
    codes = []

    def keep(m):
        codes.append(m.group(0))
        return f"MDCODE{len(codes) - 1}Z"

    def display(m):
        line_start = m.string.rfind("\n", 0, m.start()) + 1
        prefix = m.string[line_start:m.start()]
        indent = prefix if not prefix.strip() else ""
        return "\n\n" + indent + tex_store(m.group(1), True) + "\n\n"

    def bare(m):
        return display(m) if re.search(r"\\[A-Za-z]", m.group(1)) else m.group(0)

    text = re.sub(r"(?ms)^[ \t]*(```|~~~).*?^[ \t]*\1[^\n]*$", keep, text)
    text = re.sub(r"(`+).+?\1", keep, text)
    text = re.sub(r"(?s)\$\$(.+?)\$\$", display, text)
    text = re.sub(r"(?s)\\\[(.+?)\\\]", display, text)
    # Ters eğik çizgileri kaybolmuş "[ … ]" / "( … )" formülleri (bazı kopyalama araçları siliyor).
    text = re.sub(r"(?ms)^[ \t]*\[[ \t]*\n(.*?)\n[ \t]*\][ \t]*$", bare, text)
    text = re.sub(r"(?m)^[ \t]*\[ +(\\[A-Za-z].*?) +\][ \t]*$", display, text)
    text = re.sub(r"(?s)\\\((.+?)\\\)", lambda m: tex_store(m.group(1), False), text)
    text = re.sub(r"(?<![\\$\w])\$(?![\s$])([^$\n]+?)(?<![\s\\])\$(?![\w$])", lambda m: tex_store(m.group(1), False), text)
    text = re.sub(r"\( ([^\n]*?\\[A-Za-z][^\n]*?) \)", lambda m: tex_store(m.group(1), False), text)
    return re.sub(r"MDCODE(\d+)Z", lambda m: codes[int(m.group(1))], text)


def restore_html(h):
    h = re.sub(r"<p>MDMATHB(\d+)Z</p>", lambda m: '<p style="text-align:center">' + TEX_MATH[int(m.group(1))] + "</p>", h)
    return re.sub(r"MDMATH[BI](\d+)Z", lambda m: TEX_MATH[int(m.group(1))], h)


def restore_plain(t):
    return re.sub(r"MDMATH[BI](\d+)Z", lambda m: tex_plain(TEX_MATH[int(m.group(1))]), t)
