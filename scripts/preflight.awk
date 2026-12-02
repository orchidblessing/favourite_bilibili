# ============================================================ 工具
function trim(s) { gsub(/^[ \t\r]+/, "", s); gsub(/[ \t\r]+$/, "", s); return s }

# 去掉访问修饰符 / 属性包装，只留声明关键字打头
function strip_mods(s,   prev) {
  s = trim(s)
  prev = ""
  while (prev != s) {
    prev = s
    sub(/^@[A-Za-z_][A-Za-z0-9_]*([ \t]*\([^)]*\))?[ \t]+/, "", s)
    sub(/^(private|fileprivate|internal|public|open|final|override|mutating|nonisolated|convenience|required|weak|unowned|lazy|indirect|dynamic)[ \t]+/, "", s)
  }
  return s
}

# 从函数签名取形参内部名：func f(_ a: T, b c: T, d: T = x) -> " a c d "
function extract_params(s,   i, j, n, depth, inner, parts, m, k, p, last, out, c) {
  i = index(s, "(")
  if (i == 0) return ""
  n = length(s); depth = 0; inner = ""
  for (j = i; j <= n; j++) {
    c = substr(s, j, 1)
    if (c == "(") { depth++; if (depth == 1) continue }
    if (c == ")") { depth--; if (depth == 0) break }
    inner = inner c
  }
  out = " "
  m = split(inner, parts, ",")
  for (k = 1; k <= m; k++) {
    p = parts[k]
    if (index(p, ":") == 0) continue
    sub(/:.*$/, "", p)
    last = ""
    while (match(p, /[A-Za-z_][A-Za-z0-9_]*/)) {
      last = substr(p, RSTART, RLENGTH)
      p = substr(p, RSTART + RLENGTH)
    }
    if (last != "" && last != "_") out = out last " "
  }
  return out
}

function is_local(tok,   d) {
  for (d = 0; d <= D; d++) if (index(LOC[d], " " tok " ")) return 1
  return 0
}
function is_param(tok,   d) {
  for (d = 0; d <= D; d++) if (index(PARAM[d], " " tok " ")) return 1
  return 0
}

function report(msg) {
  printf "%s:%d: %s\n", FNAME, LN, msg
  ERR++
}

# ============================================================ phase 1：成员表
function registry_line(l,   line, s, isType, nm, n, p, kw, o, c, i) {
  line = l
  sub(/\/\/.*/, "", line)
  s = strip_mods(line)

  isType = 0
  if (s ~ /^(class|struct|enum|extension|actor)[ \t]+[A-Za-z_]/ && s !~ /^class[ \t]+(func|var|let|subscript)/) isType = 1
  if (s ~ /^class[ \t]+(func|var|let|subscript)/) sub(/^class[ \t]+/, "static ", s)

  if (isType) {
    nm = s
    sub(/^(class|struct|enum|extension|actor)[ \t]+/, "", nm)
    sub(/[^A-Za-z0-9_].*/, "", nm)
    pending = nm
  } else if (s ~ /^static[ \t]+/ && K1[D] == "type") {
    n = split(s, p, /[ \t]+/)
    if (n >= 3) {
      kw = p[2]; nm = p[3]
      sub(/[^A-Za-z0-9_].*/, "", nm)
      if ((kw == "func" || kw == "var" || kw == "let" || kw == "subscript" || kw == "init") && nm != "" && TY[D] != "") {
        S[TY[D] SUBSEP nm] = 1
        if (kw == "func") SF[TY[D] SUBSEP nm] = 1
      }
    }
  } else if (s ~ /^(func|var|let|init|subscript|deinit)[ \t(]/ && K1[D] == "type") {
    n = split(s, p, /[ \t]+/)
    if (n >= 2) {
      nm = p[2]
      sub(/[^A-Za-z0-9_].*/, "", nm)
      if (nm != "" && TY[D] != "") I[TY[D] SUBSEP nm] = 1
    }
  }

  o = gsub(/\{/, "{", line); c = gsub(/\}/, "}", line)
  for (i = 1; i <= o; i++) {
    D++
    TY[D] = (i == 1 && isType) ? pending : TY[D - 1]
    K1[D] = (i == 1 && isType) ? "type" : "other"
  }
  for (i = 1; i <= c; i++) { if (D > 0) { TY[D] = ""; K1[D] = ""; D-- } }
}

# ============================================================ phase 2：逐行作用域分析
function evaluate(k,   d, tf, ty, tok, key, g) {
  tok = IDS[k]
  tf = -1
  for (d = D; d >= 0; d--) if (KIND[d] == "type") { tf = d; break }
  if (tf < 0) return
  ty = TYPE[tf]
  if (ty == "") return
  if (PRES[k] == ".") return            # Self.x / Type.x 已限定
  if (NXTS[k] == ":") return            # 关键字参数标签 / 类型标注，不是取值
  if (tok == ty) return
  key = ty SUBSEP tok

  # 3. 实例上下文裸用静态成员
  g = -1
  for (d = D; d >= 0; d--) if (KIND[d] == "instance") { g = d; break }
  if (g >= 0 && (key in S) && !(key in I) && !is_local(tok)) {
    report("实例上下文裸用静态成员 '" tok "'，应写成 Self." tok)
    return
  }
  # 4. 形参遮蔽同名静态方法，却按裸名调用
  if ((key in SF) && NXTS[k] == "(" && is_param(tok)) {
    report("形参 '" tok "' 遮蔽了同名静态方法，应写成 Self." tok "(...)")
  }
}

function scanline(raw,   line, ln, i, j, p, ch, c2, two, three, CODE, nt, tk, s, kind, tname, params, tmpc, seg, n2, q, ncode, cur, k, c, firstBrace) {
  if (index(raw, "preflight-ignore")) return

  line = raw
  ln = length(line)
  CODE = ""; nt = 0; i = 1
  while (i <= ln) {
    if (INMULTI) {
      if (substr(line, i, 3) == "\"\"\"") { INMULTI = 0; CODE = CODE "\"\""; i += 3; continue }
      i++; continue
    }
    if (INBLOCK) {
      if (substr(line, i, 2) == "*/") { INBLOCK = 0; i += 2; continue }
      i++; continue
    }
    if (INRAW) {
      if (substr(line, i, 1) == "\"") {
        ok = 1
        for (p = 1; p <= RAWK; p++) if (substr(line, i + p, 1) != "#") { ok = 0; break }
        if (ok) { INRAW = 0; i += 1 + RAWK; continue }
      }
      i++; continue
    }
    if (INSTR) {
      ch = substr(line, i, 1)
      if (ch == "\\") { i += 2; continue }
      if (ch == "\"") { INSTR = 0; CODE = CODE "\"" }
      i++; continue
    }
    two = substr(line, i, 2)
    if (two == "//") break
    if (two == "/*") { INBLOCK = 1; i += 2; continue }
    three = substr(line, i, 3)
    if (three == "\"\"\"") { INMULTI = 1; CODE = CODE "\"\""; i += 3; continue }
    ch = substr(line, i, 1)
    if (ch == "\"") {
      # raw string：#"…" / ##"…"##
      p = i - 1; RAWK = 0
      while (p >= 1 && substr(line, p, 1) == "#") { RAWK++; p-- }
      if (RAWK > 0) { INRAW = 1 } else { INSTR = 1 }
      CODE = CODE "\""
      i++; continue
    }
    if (ch ~ /[A-Za-z_]/) {
      j = i; tk = ""
      while (j <= ln) {
        c2 = substr(line, j, 1)
        if (c2 ~ /[A-Za-z0-9_]/) { tk = tk c2; j++ } else break
      }
      p = i - 1
      while (p >= 1 && substr(line, p, 1) == " ") p--
      nt++
      IDS[nt] = tk
      PRES[nt] = (p >= 1) ? substr(line, p, 1) : ""
      NXTS[nt] = substr(line, j, 1)
      CPOS[nt] = length(CODE) + 1
      CODE = CODE tk
      i = j; continue
    }
    CODE = CODE ch
    i++
  }

  s = strip_mods(CODE)
  kind = "none"; tname = ""; params = ""
  if (s ~ /^(class|struct|enum|extension|actor)[ \t]+[A-Za-z_]/ && s !~ /^class[ \t]+(func|var|let|subscript)/) {
    kind = "type"
    tname = s
    sub(/^(class|struct|enum|extension|actor)[ \t]+/, "", tname)
    sub(/[^A-Za-z0-9_].*/, "", tname)
  } else if (KIND[D] == "type") {
    # 只有直接位于类型体内才算成员声明；函数体内的 let/var 是局部变量
    if (s ~ /^class[ \t]+(func|var|let|subscript)/) sub(/^class[ \t]+/, "static ", s)
    if (s ~ /^static[ \t]+/) {
      kind = "static"
      if (s ~ /^static[ \t]+(func|init)/) params = extract_params(s)
    } else if (s ~ /^(func|var|let|init|subscript)[ \t(]/) {
      kind = "instance"
      if (s ~ /^(func|init)/) params = extract_params(s)
    }
  }

  # 本行的局部绑定挂到当前帧（成员声明行除外，否则 static let allId 会被当成局部名）
  if (kind == "none") {
    tmpc = CODE
    while (match(tmpc, /(^|[^A-Za-z0-9_])(let|var|for)[ \t]+[A-Za-z_][A-Za-z0-9_]*/)) {
      seg = substr(tmpc, RSTART, RLENGTH)
      n2 = split(seg, q, /[ \t]+/)
      if (n2 > 0 && q[n2] != "") LOC[D] = LOC[D] q[n2] " "
      tmpc = substr(tmpc, RSTART + RLENGTH)
    }
  }

  ncode = length(CODE)
  cur = 1; k = 1; firstBrace = 0
  while (cur <= ncode) {
    while (k <= nt && CPOS[k] <= cur) { evaluate(k); k++ }
    c = substr(CODE, cur, 1)
    if (c == "{") {
      D++
      if (firstBrace == 0 && kind != "none") {
        KIND[D] = kind; TYPE[D] = tname; PARAM[D] = params; firstBrace = 1
      } else {
        KIND[D] = "other"; TYPE[D] = ""; PARAM[D] = ""
      }
      LOC[D] = ""
    } else if (c == "}") {
      if (D > 0) { LOC[D] = ""; PARAM[D] = ""; KIND[D] = ""; TYPE[D] = ""; D-- }
    } else if (c == "(") { PAREN++ }
    else if (c == ")") { PAREN-- }
    else if (c == "[") { BRACK++ }
    else if (c == "]") { BRACK-- }
    cur++
  }
  while (k <= nt) { evaluate(k); k++ }
}

# ============================================================ 主流程
BEGIN {
  nf = 0
  for (i = 1; i < ARGC; i++) { FILES[++nf] = ARGV[i]; ARGV[i] = "" }
  if (nf == 0) { print "preflight: 没有输入文件" ; exit 3 }

  # phase 1
  for (fi = 1; fi <= nf; fi++) {
    f = FILES[fi]
    D = 0; TY[0] = ""; K1[0] = "other"; pending = ""
    while ((getline l < f) > 0) registry_line(l)
    close(f)
  }

  ERR = 0; BAD = 0
  for (fi = 1; fi <= nf; fi++) {
    FNAME = FILES[fi]
    D = 0; KIND[0] = "root"; TYPE[0] = ""; PARAM[0] = ""; LOC[0] = ""
    INBLOCK = 0; INSTR = 0; INMULTI = 0; INRAW = 0; RAWK = 0
    PAREN = 0; BRACK = 0; LN = 0
    while ((getline l < FNAME) > 0) { LN++; scanline(l) }
    close(FNAME)
    if (D != 0)  { printf "%s: 花括号不配平（结尾深度 %d）\n", FNAME, D; BAD++ }
    if (PAREN != 0) { printf "%s: 圆括号不配平（差 %d）\n", FNAME, PAREN; BAD++ }
    if (BRACK != 0) { printf "%s: 方括号不配平（差 %d）\n", FNAME, BRACK; BAD++ }
  }

  if (ERR == 0 && BAD == 0) {
    printf "preflight: %d 个文件通过（作用域检查 + 括号配平）\n", nf
    exit 0
  }
  if (ERR > 0) printf "preflight: 命中 %d 处作用域错误\n", ERR
  exit 1
}
