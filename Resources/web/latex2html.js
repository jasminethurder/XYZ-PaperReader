// 轻量 LaTeX → HTML 转换（用于逐段双语视图）
(function () {
  const esc = window.escapeHtml;

  const THM = {
    theorem: ["Theorem", "定理"], thm: ["Theorem", "定理"], lemma: ["Lemma", "引理"], lem: ["Lemma", "引理"],
    proposition: ["Proposition", "命题"], prop: ["Proposition", "命题"], corollary: ["Corollary", "推论"], cor: ["Corollary", "推论"],
    definition: ["Definition", "定义"], defn: ["Definition", "定义"], definition_: ["Definition", "定义"], remark: ["Remark", "注"], rem: ["Remark", "注"],
    example: ["Example", "例"], assumption: ["Assumption", "假设"], conjecture: ["Conjecture", "猜想"], claim: ["Claim", "断言"],
    observation: ["Observation", "观察"], fact: ["Fact", "事实"], hypothesis: ["Hypothesis", "假说"], note: ["Note", "注"],
    problem: ["Problem", "问题"], question: ["Question", "问题"], property: ["Property", "性质"], principle: ["Principle", "原则"],
    finding: ["Finding", "发现"], takeaway: ["Takeaway", "要点"], insight: ["Insight", "洞见"],
  };
  const MATH_ENVS = new Set(["equation", "equation*", "align", "align*", "gather", "gather*", "multline", "multline*", "flalign", "flalign*",
    "alignat", "alignat*", "eqnarray", "eqnarray*", "displaymath", "math", "dmath", "dmath*"]);
  const FIG_ENVS = new Set(["figure", "figure*", "wrapfigure", "SCfigure", "marginfigure", "sidewaysfigure", "subfigure"]);
  const TAB_ENVS = new Set(["table", "table*", "wraptable", "SCtable", "sidewaystable", "margintable", "subtable"]);
  const TABULAR = new Set(["tabular", "tabular*", "tabularx", "tabulary", "tblr", "longtable", "longtable*", "NiceTabular", "array"]);
  const VERB = new Set(["verbatim", "verbatim*", "Verbatim", "lstlisting", "minted", "alltt", "spverbatim", "BVerbatim"]);
  const GRAPHICS = new Set(["tikzpicture", "picture", "forest", "axis", "pgfpicture", "circuitikz", "tikzcd"]);
  const SKIP_ENVS = new Set(["thebibliography", "comment", "icmlauthorlist", "filecontents", "filecontents*"]);
  const LIST = { itemize: "ul", enumerate: "ol", description: "ul", compactitem: "ul", compactenum: "ol", inparaenum: "ol", asparaenum: "ol" };

  // 无输出、需吞掉参数的命令：[可选参数个数, 必选参数个数]
  const SILENT = {
    label: [0, 1], vspace: [0, 1], hspace: [0, 1], vskip: [0, 0], hskip: [0, 0], setlength: [0, 2], addtolength: [0, 2], setcounter: [0, 2],
    addtocounter: [0, 2], stepcounter: [0, 1], bibliographystyle: [0, 1], bibliography: [0, 1], maketitle: [0, 0], tableofcontents: [0, 0],
    newpage: [0, 0], clearpage: [0, 0], cleardoublepage: [0, 0], noindent: [0, 0], indent: [0, 0], centering: [0, 0], raggedright: [0, 0],
    raggedleft: [0, 0], medskip: [0, 0], smallskip: [0, 0], bigskip: [0, 0], vfill: [0, 0], hfill: [0, 0], par: [0, 0], appendix: [0, 0],
    newline: [0, 0], linebreak: [1, 0], pagebreak: [1, 0], nopagebreak: [1, 0], sloppy: [0, 0], normalsize: [0, 0], small: [0, 0],
    footnotesize: [0, 0], scriptsize: [0, 0], tiny: [0, 0], large: [0, 0], Large: [0, 0], LARGE: [0, 0], huge: [0, 0], Huge: [0, 0],
    phantomsection: [0, 0], protect: [0, 0], relax: [0, 0], ignorespaces: [0, 0], unskip: [0, 0], null: [0, 0], leavevmode: [0, 0],
    newcommand: [2, 2], renewcommand: [2, 2], providecommand: [2, 2], def: [0, 0], let: [0, 0], hypersetup: [0, 1], captionsetup: [1, 1],
    thispagestyle: [0, 1], pagestyle: [0, 1], linenumbers: [0, 0], nolinenumbers: [0, 0], color: [1, 1], addcontentsline: [0, 3],
    twocolumn: [0, 0], onecolumn: [0, 0], balance: [0, 0], FloatBarrier: [0, 0], printbibliography: [1, 0], nocite: [0, 1],
    vspace_: [0, 1], resizebox: [0, 2], scalebox: [0, 1], icmltitlerunning: [0, 1], icmlkeywords: [0, 1], icmlsetsymbol: [0, 2],
    printAffiliationsAndNotice: [0, 1], fancyhead: [1, 1], fancyfoot: [1, 1], markboth: [0, 2], hyperlink: [0, 1], hypertarget: [0, 1],
    phantom: [0, 1], hphantom: [0, 1], vphantom: [0, 1], rule: [1, 2], titleformat: [1, 5], titlespacing: [0, 4], appendixparttrue: [0, 0],
    // 下面这些会显示内容（第二个参数之后）
  };
  const SYMBOLS = {
    ldots: "…", dots: "…", cdots: "⋯", textellipsis: "…", LaTeX: "LaTeX", TeX: "TeX", textendash: "–", textemdash: "—",
    textbullet: "•", S: "§", P: "¶", copyright: "©", textregistered: "®", texttrademark: "™", dag: "†", ddag: "‡", textdagger: "†",
    textasciitilde: "~", textbackslash: "\\", textbar: "|", textless: "<", textgreater: ">", textquotedblleft: "“", textquotedblright: "”",
    checkmark: "✓", cmark: "✓", xmark: "✗", times: "×", pm: "±", ie: "i.e.", eg: "e.g.", etal: "et al.", wrt: "w.r.t.", etc: "etc.",
    aa: "å", ss: "ß", o: "ø", O: "Ø", ae: "æ", AE: "Æ", oe: "œ", l: "ł", L: "Ł", i: "ı", j: "ȷ", quad: " ", qquad: "  ",
    textdegree: "°", degree: "°", euro: "€", pounds: "£", textsuperscript: null,
  };
  const ACCENTS = { "'": "́", "`": "̀", "^": "̂", '"': "̈", "~": "̃", "=": "̄", ".": "̇", c: "̧", v: "̌", u: "̆", H: "̋", r: "̊", k: "̨" };

  function isLetter(ch) { return /[A-Za-z@]/.test(ch); }

  function readGroup(s, i) {
    // s[i] === '{'
    let depth = 0;
    for (let j = i; j < s.length; j++) {
      const c = s[j];
      if (c === "\\") { j++; continue; }
      if (c === "{") depth++;
      else if (c === "}") { depth--; if (depth === 0) return { content: s.slice(i + 1, j), end: j + 1 }; }
    }
    return { content: s.slice(i + 1), end: s.length };
  }
  function readOptional(s, i) {
    let depth = 0;
    for (let j = i; j < s.length; j++) {
      const c = s[j];
      if (c === "\\") { j++; continue; }
      if (c === "{") { const g = readGroup(s, j); j = g.end - 1; continue; }
      if (c === "[") depth++;
      else if (c === "]") { depth--; if (depth === 0) return { content: s.slice(i + 1, j), end: j + 1 }; }
    }
    return null;
  }
  function skipWS(s, i) { while (i < s.length && /[ \t\n]/.test(s[i])) i++; return i; }

  // 读取参数：opt 个可选 + man 个必选，返回 {opts, args, end}
  function readArgs(s, i, opt, man) {
    const opts = [], args = [];
    let j = i;
    for (let k = 0; k < opt; k++) {
      const p = skipWS(s, j);
      if (s[p] === "[") { const r = readOptional(s, p); if (r) { opts.push(r.content); j = r.end; continue; } }
      break;
    }
    for (let k = 0; k < man; k++) {
      const p = skipWS(s, j);
      if (s[p] === "{") { const g = readGroup(s, p); args.push(g.content); j = g.end; }
      else if (s[p] === "\\") {
        let q = p + 1;
        if (isLetter(s[q])) { while (q < s.length && isLetter(s[q])) q++; } else q++;
        args.push(s.slice(p, q)); j = q;
      } else if (p < s.length && man > 0 && !/[\s}]/.test(s[p])) { args.push(s[p]); j = p + 1; }
      else break;
      // 必选参数之间可能还有可选参数（如 \newcommand{\x}[1]{...}）
      if (k < man - 1) {
        let p2 = skipWS(s, j);
        while (s[p2] === "[") { const r = readOptional(s, p2); if (!r) break; j = r.end; p2 = skipWS(s, j); }
      }
    }
    return { opts, args, end: j };
  }

  function findEnvEnd(s, from, env) {
    const b = "\\begin{" + env + "}", e = "\\end{" + env + "}";
    let depth = 1, i = from;
    while (i < s.length) {
      const nb = s.indexOf(b, i), ne = s.indexOf(e, i);
      if (ne < 0) return s.length;
      if (nb >= 0 && nb < ne) { depth++; i = nb + b.length; continue; }
      depth--;
      if (depth === 0) return ne;
      i = ne + e.length;
    }
    return s.length;
  }

  function findInlineDollar(s, i) {
    for (let j = i; j < s.length; j++) {
      const c = s[j];
      if (c === "\\") { j++; continue; }
      if (c === "$") return j;
      if (c === "\n" && s[j + 1] === "\n") return -1;
    }
    return -1;
  }

  function splitTop(s, sep) {
    // 在顶层（不在花括号内、不在 $ 内）按分隔符拆分；sep 为字符串
    const parts = [];
    let depth = 0, inMath = false, last = 0;
    for (let j = 0; j < s.length; j++) {
      const c = s[j];
      if (c === "\\") {
        if (sep === "\\\\" && s[j + 1] === "\\" && depth === 0 && !inMath) { parts.push(s.slice(last, j)); j++; last = j + 1; continue; }
        j++; continue;
      }
      if (c === "{") depth++;
      else if (c === "}") depth--;
      else if (c === "$") inMath = !inMath;
      else if (sep === "&" && c === "&" && depth === 0 && !inMath) { parts.push(s.slice(last, j)); last = j + 1; }
    }
    parts.push(s.slice(last));
    return parts;
  }

  class Ctx {
    constructor(o) {
      this.lang = o.lang || "zh";
      this.macros = o.macros || {};
      this.images = o.images || {};
      this.labels = o.labels || {};
      this.cites = o.cites || {};
      this.headNums = o.headNums || [];
      this.headIdx = 0;
      this.depth = 0;
    }
    t(en, zh) { return this.lang === "zh" ? zh : en; }
  }

  function cleanMath(tex) {
    return tex.replace(/\\label\{[^}]*\}/g, "").replace(/\\(nonumber|notag)\b/g, "")
      .replace(/\\intertext\{([^}]*)\}/g, "\\text{$1}").replace(/\\(?:qedhere|displaystyle\s*$)/g, "");
  }
  function mathHTML(tex, display, ctx) { return renderMath(cleanMath(tex), display, ctx.macros); }

  function envMath(env, body, ctx) {
    const base = env.replace("*", "");
    let tex;
    switch (base) {
      case "align": case "flalign": tex = "\\begin{aligned}" + body + "\\end{aligned}"; break;
      case "alignat": tex = "\\begin{alignedat}" + body + "\\end{alignedat}"; break;
      case "gather": case "multline": tex = "\\begin{gathered}" + body + "\\end{gathered}"; break;
      case "eqnarray": tex = "\\begin{array}{rcl}" + body + "\\end{array}"; break;
      default: tex = body;
    }
    // 编号
    const m = /\\label\{([^}]*)\}/.exec(body);
    const num = m && ctx.labels[m[1]] ? '<span class="eqnum">(' + esc(ctx.labels[m[1]]) + ")</span>" : "";
    return '<div class="eq">' + mathHTML(tex, true, ctx) + num + "</div>";
  }

  function resolveRef(cmd, keys, ctx) {
    return keys.split(",").map((k) => {
      k = k.trim();
      const n = ctx.labels[k];
      const prefix = (k.split(":")[0] || "").toLowerCase();
      const names = {
        fig: ["Figure", "图"], figure: ["Figure", "图"], tab: ["Table", "表"], table: ["Table", "表"], sec: ["Section", "第"], section: ["Section", "第"],
        subsec: ["Section", "第"], app: ["Appendix", "附录"], appendix: ["Appendix", "附录"], eq: ["Eq.", "式"], eqn: ["Eq.", "式"],
        thm: ["Theorem", "定理"], lem: ["Lemma", "引理"], prop: ["Proposition", "命题"], cor: ["Corollary", "推论"], def: ["Definition", "定义"],
        alg: ["Algorithm", "算法"], algo: ["Algorithm", "算法"], assump: ["Assumption", "假设"], rem: ["Remark", "注"],
      };
      const num = n !== undefined ? n : "?";
      if (cmd === "eqref") return "(" + esc(num) + ")";
      if (cmd === "cref" || cmd === "Cref" || cmd === "autoref" || cmd === "Autoref") {
        const nm = names[prefix];
        if (nm) {
          if (ctx.lang === "zh") {
            if (nm[1] === "第") return "第 " + esc(num) + " 节";
            if (nm[1] === "式") return "式 (" + esc(num) + ")";
            return nm[1] + " " + esc(num);
          }
          return nm[0] + " " + (nm[0] === "Eq." ? "(" + esc(num) + ")" : esc(num));
        }
      }
      return esc(num);
    }).join(", ");
  }

  function citeHTML(cmd, keys, opts, ctx) {
    const nums = keys.split(",").map((k) => k.trim()).filter(Boolean).map((k) => {
      const v = ctx.cites[k];
      return '<span class="cite" title="' + esc(k) + '">' + esc(v || k) + "</span>";
    });
    let inner = nums.join(", ");
    if (opts && opts.length) {
      const pre = opts.length > 1 ? opts[0] : "", post = opts.length > 1 ? opts[1] : opts[0];
      inner = (pre ? esc(pre) + " " : "") + inner + (post ? ", " + esc(post) : "");
    }
    if (cmd === "citeauthor" || cmd === "citeyear") return inner;
    return '<span class="cites">[' + inner + "]</span>";
  }

  function imageURL(path, ctx) {
    let u = ctx.images[path] || ctx.images[path.trim()];
    if (!u) return null;
    // file:///xxx → pr://file/xxx
    u = u.replace(/^file:\/\//, "pr://file");
    if (/\.pdf$/i.test(u) || /\.eps$/i.test(u)) u += "?img=1";
    return u;
  }

  // 根据 \includegraphics 的选项决定显示尺寸
  function imgTag(opts, path, ctx) {
    const u = imageURL(path, ctx);
    if (!u) return "";
    const o = opts || "";
    const hm = /height\s*=\s*([\d.]+)\s*(em|ex)/.exec(o);
    if (hm) return '<img class="inline" style="height:' + (parseFloat(hm[1]) * (hm[2] === "ex" ? 0.5 : 1)) + 'em" src="' + esc(u) + '">';
    let style = "";
    const wm = /width\s*=\s*([\d.]*)\s*\\(linewidth|columnwidth|textwidth|hsize|paperwidth)/.exec(o);
    if (wm) {
      const f = wm[1] === "" ? 1 : parseFloat(wm[1]);
      style = "width:" + Math.max(20, Math.min(100, Math.round(f * 100))) + "%";
    } else {
      const am = /width\s*=\s*([\d.]+)\s*(cm|mm|in|pt|bp)/.exec(o);
      if (am) {
        const px = { cm: 37.8, mm: 3.78, in: 96, pt: 1.33, bp: 1.33 }[am[2]] * parseFloat(am[1]) * 1.5;
        style = "width:" + Math.round(px) + "px";
      }
    }
    return '<img class="fig" loading="lazy" ' + (style ? 'style="' + style + '" ' : "") + 'src="' + esc(u) + '">';
  }

  function collectImages(body, ctx) {
    const imgs = [];
    const re = /\\includegraphics\*?(?:\[([^\]]*)\])?\{([^}]+)\}/g;
    let m;
    while ((m = re.exec(body))) { const t = imgTag(m[1], m[2], ctx); if (t) imgs.push(t); }
    return imgs;
  }

  function subCaption(body, ctx) {
    const ci = body.search(/\\(sub)?caption\s*[\[{]/);
    if (ci < 0) return "";
    let j = body.indexOf(body.startsWith("\\subcaption", ci) ? "\\subcaption" : "\\caption", ci);
    j += body.startsWith("\\subcaption", ci) ? 11 : 8;
    j = skipWS(body, j);
    if (body[j] === "[") { const r = readOptional(body, j); if (r) j = skipWS(body, r.end); }
    if (body[j] !== "{") return "";
    return '<div class="subcap">' + latex(readGroup(body, j).content, ctx) + "</div>";
  }

  function renderFigure(env, body, ctx, isTable) {
    const imgs = [];
    // 子图（subfigure / minipage）按其宽度并排显示
    const subRe = /\\begin\{(subfigure|minipage|subtable)\}(?:\[[^\]]*\])?\{([^}]*)\}([\s\S]*?)\\end\{\1\}/g;
    let sm, rest = body, subs = [];
    while ((sm = subRe.exec(body))) {
      const wm = /([\d.]*)\s*\\(linewidth|columnwidth|textwidth|hsize)/.exec(sm[2]);
      const pct = wm ? Math.round((wm[1] === "" ? 1 : parseFloat(wm[1])) * 100) : 48;
      const inner = collectImages(sm[3], ctx);
      if (inner.length) subs.push('<div class="sub" style="width:' + Math.max(15, Math.min(100, pct)) + '%">' + inner.join("") + subCaption(sm[3], ctx) + "</div>");
      rest = rest.replace(sm[0], "");
    }
    if (subs.length) imgs.push(...subs);
    imgs.push(...collectImages(rest, ctx));
    let caption = "";
    const ci = body.search(/\\caption(of)?\s*[\[{]/);
    let capHTML = "";
    if (ci >= 0) {
      let j = ci + (body.startsWith("\\captionof", ci) ? 10 : 8);
      if (body.startsWith("\\captionof", ci)) { const g0 = readGroup(body, skipWS(body, j)); j = g0.end; }
      j = skipWS(body, j);
      if (body[j] === "[") { const r = readOptional(body, j); if (r) j = skipWS(body, r.end); }
      if (body[j] === "{") caption = readGroup(body, j).content;
    }
    const lab = /\\label\{([^}]*)\}/.exec(body);
    const num = lab && ctx.labels[lab[1]] ? ctx.labels[lab[1]] : "";
    const kind = isTable ? ctx.t("Table", "表") : ctx.t("Figure", "图");
    if (caption) capHTML = "<figcaption><b>" + kind + (num ? " " + esc(num) : "") + (ctx.lang === "zh" ? "：" : ". ") + "</b>" + latex(caption, ctx) + "</figcaption>";
    let tableHTML = "";
    if (isTable || !imgs.length) {
      // 渲染表格
      for (const t of TABULAR) {
        const b = "\\begin{" + t + "}";
        const s = body.indexOf(b);
        if (s >= 0) {
          const e = findEnvEnd(body, s + b.length, t);
          tableHTML += renderTabular(t, body.slice(s + b.length, e), ctx);
          break;
        }
      }
      if (!tableHTML && !imgs.length) {
        if (/\\begin\{(algorithmic|algorithm)/.test(body)) tableHTML = '<pre class="algo">' + esc(body.replace(/\\caption[\s\S]*$/, "").trim()) + "</pre>";
        else if (/tikzpicture|pgfplots|\\begin\{axis\}/.test(body)) tableHTML = '<div class="placeholder">' + ctx.t("[Graphic: see PDF]", "[图形，请查看 PDF]") + "</div>";
      }
    }
    if (isTable) return '<figure class="tbl">' + capHTML + tableHTML + "</figure>";
    return '<figure><div class="imgs">' + imgs.join("") + "</div>" + tableHTML + capHTML + "</figure>";
  }

  function renderTabular(env, body, ctx) {
    let s = body;
    // 列格式
    let p = skipWS(s, 0);
    if (env === "tabular*" || env === "tabularx" || env === "tabulary") { if (s[p] === "{") { s = s.slice(readGroup(s, p).end); p = skipWS(s, 0); } }
    if (s[p] === "[") { const r = readOptional(s, p); if (r) { s = s.slice(r.end); p = skipWS(s, 0); } }
    if (s[p] === "{") s = s.slice(readGroup(s, p).end);
    s = s.replace(/\\(toprule|midrule|bottomrule|hline|endhead|endfirsthead|endfoot|endlastfoot|addlinespace|specialrule\{[^}]*\}\{[^}]*\}\{[^}]*\})(\[[^\]]*\])?/g, "")
      .replace(/\\(cline|cmidrule)(\([^)]*\))?\{[^}]*\}/g, "")
      .replace(/\\rowcolor(\[[^\]]*\])?\{[^}]*\}/g, "");
    const rows = splitTop(s, "\\\\").map((r) => r.trim()).filter((r) => r.replace(/\[[^\]]*\]/, "").trim().length);
    let html = '<div class="tabwrap"><table class="tab">';
    rows.forEach((row, ri) => {
      row = row.replace(/^\[[^\]]*\]/, "");
      const cells = splitTop(row, "&");
      html += "<tr>";
      for (let c of cells) {
        c = c.trim();
        let span = 1;
        const mc = /^\\multicolumn\{(\d+)\}\{[^}]*\}\{([\s\S]*)\}$/.exec(c);
        if (mc) { span = +mc[1]; c = mc[2]; }
        const mr = /^\\multirow\{[^}]*\}\{[^}]*\}\{([\s\S]*)\}$/.exec(c);
        if (mr) c = mr[1];
        const tag = ri === 0 ? "th" : "td";
        html += "<" + tag + (span > 1 ? ' colspan="' + span + '"' : "") + ">" + latex(c, ctx) + "</" + tag + ">";
      }
      html += "</tr>";
    });
    return html + "</table></div>";
  }

  function renderList(env, body, ctx) {
    let s = body;
    const p = skipWS(s, 0);
    if (s[p] === "[") { const r = readOptional(s, p); if (r) s = s.slice(r.end); }
    // 按顶层 \item 拆分
    const items = [];
    let depth = 0, last = -1, labelStart = -1;
    const re = /\\item\b|\\begin\{|\\end\{/g;
    let m;
    const starts = [];
    while ((m = re.exec(s))) {
      if (m[0] === "\\begin{") depth++;
      else if (m[0] === "\\end{") depth--;
      else if (depth === 0) starts.push(m.index);
    }
    for (let k = 0; k < starts.length; k++) {
      let seg = s.slice(starts[k] + 5, k + 1 < starts.length ? starts[k + 1] : s.length);
      let label = null;
      const q = skipWS(seg, 0);
      if (seg[q] === "[") { const r = readOptional(seg, q); if (r) { label = r.content; seg = seg.slice(r.end); } }
      items.push({ label, seg });
    }
    const tag = LIST[env] || "ul";
    let html = "<" + tag + (env === "description" ? ' class="desc"' : "") + ">";
    for (const it of items) {
      html += "<li>" + (it.label !== null ? "<b>" + latex(it.label, ctx) + "</b> " : "") + latex(it.seg.trim(), ctx) + "</li>";
    }
    return html + "</" + tag + ">";
  }

  function thmInfo(env) {
    const base = env.replace("*", "").toLowerCase();
    if (THM[base]) return THM[base];
    for (const k of Object.keys(THM)) if (base.startsWith(k)) return THM[k];
    return null;
  }

  function renderEnv(env, body, ctx) {
    if (MATH_ENVS.has(env)) return envMath(env, body, ctx);
    if (env === "subequations") return latex(body, ctx);
    if (LIST[env]) return renderList(env, body, ctx);
    if (FIG_ENVS.has(env)) return renderFigure(env, stripLeadingArgs(body, env), ctx, false);
    if (TAB_ENVS.has(env)) return renderFigure(env, stripLeadingArgs(body, env), ctx, true);
    if (TABULAR.has(env)) return renderTabular(env, body, ctx);
    if (VERB.has(env)) return '<pre class="code">' + esc(body.replace(/^\[[^\]]*\]/, "").replace(/^\{[^}]*\}/, "")) + "</pre>";
    if (GRAPHICS.has(env)) return '<div class="placeholder">' + ctx.t("[Graphic: see PDF]", "[图形，请查看 PDF]") + "</div>";
    if (SKIP_ENVS.has(env)) return "";
    if (env === "algorithm" || env === "algorithm*" || env === "algorithmic") return renderFigure(env, body, ctx, false);
    if (env === "abstract") return '<div class="abstract"><div class="abs-title">' + ctx.t("Abstract", "摘要") + "</div>" + latex(body, ctx) + "</div>";
    if (env === "proof") {
      let b = body, title = ctx.t("Proof", "证明");
      const p = skipWS(b, 0);
      if (b[p] === "[") { const r = readOptional(b, p); if (r) { title = latex(r.content, ctx); b = b.slice(r.end); } }
      return '<div class="proof"><i>' + title + (ctx.lang === "zh" ? "。" : ".") + "</i> " + latex(b, ctx) + ' <span class="qed">∎</span></div>';
    }
    const info = thmInfo(env);
    if (info) {
      let b = body, extra = "";
      const p = skipWS(b, 0);
      if (b[p] === "[") { const r = readOptional(b, p); if (r) { extra = " (" + latex(r.content, ctx) + ")"; b = b.slice(r.end); } }
      return '<div class="thm"><span class="thm-head">' + (ctx.lang === "zh" ? info[1] : info[0]) + extra + (ctx.lang === "zh" ? "　" : ". ") + "</span>" + latex(b, ctx) + "</div>";
    }
    if (env === "quote" || env === "quotation") return "<blockquote>" + latex(body, ctx) + "</blockquote>";
    if (env === "center") return '<div class="center">' + latex(body, ctx) + "</div>";
    return '<div class="env">' + latex(stripLeadingArgs(body, env), ctx) + "</div>";
  }

  function stripLeadingArgs(body, env) {
    let s = body, p = skipWS(s, 0);
    // [pos] / {width} 等参数
    for (let k = 0; k < 3; k++) {
      p = skipWS(s, 0);
      if (s[p] === "[") { const r = readOptional(s, p); if (r) { s = s.slice(r.end); continue; } }
      if ((env === "minipage" || env === "wrapfigure" || env === "wraptable" || env === "subfigure" || env === "subtable" || env === "multicols" || env === "adjustbox") && s[p] === "{") {
        s = s.slice(readGroup(s, p).end); continue;
      }
      break;
    }
    return s;
  }

  const FONT_SWITCH = { bf: "b", bfseries: "b", em: "i", it: "i", itshape: "i", sl: "i", slshape: "i", tt: "code", ttfamily: "code", sc: "sc", scshape: "sc",
    sf: "", sffamily: "", rm: "", rmfamily: "", small: "small", footnotesize: "small", scriptsize: "small", tiny: "small", large: "", Large: "", LARGE: "", huge: "", Huge: "", normalsize: "", upshape: "", mdseries: "" };

  function wrap(tag, inner) {
    if (!tag) return inner;
    if (tag === "sc") return '<span class="sc">' + inner + "</span>";
    if (tag === "small") return '<span class="small">' + inner + "</span>";
    return "<" + tag + ">" + inner + "</" + tag + ">";
  }

  function renderGroup(content, ctx) {
    const m = /^\s*\\([a-zA-Z]+)\b\s*/.exec(content);
    if (m && FONT_SWITCH[m[1]] !== undefined) return wrap(FONT_SWITCH[m[1]], latex(content.slice(m[0].length), ctx));
    const c = /^\s*\\color\{[^}]*\}/.exec(content);
    if (c) return latex(content.slice(c[0].length), ctx);
    return latex(content, ctx);
  }

  function command(name, s, j, ctx) {
    // 返回 { html, end }
    const one = (tag) => { const a = readArgs(s, j, 0, 1); return { html: wrap(tag, latex(a.args[0] || "", ctx)), end: a.end }; };
    switch (name) {
      case "begin": {
        const p = skipWS(s, j);
        if (s[p] !== "{") return { html: "", end: j };
        const g = readGroup(s, p);
        const env = g.content.trim();
        const e = findEnvEnd(s, g.end, env);
        const body = s.slice(g.end, e);
        return { html: renderEnv(env, body, ctx), end: Math.min(s.length, e + ("\\end{" + env + "}").length) };
      }
      case "end": { const p = skipWS(s, j); return { html: "", end: s[p] === "{" ? readGroup(s, p).end : j }; }
      case "section": case "subsection": case "subsubsection": case "chapter": case "paragraph": case "subparagraph": {
        let star = false;
        if (s[j] === "*") { star = true; j++; }
        const a = readArgs(s, j, 1, 1);
        const title = latex(a.args[0] || "", ctx);
        if (name === "paragraph" || name === "subparagraph") return { html: '<b class="para">' + title + "</b> ", end: a.end };
        const tag = { chapter: "h1", section: "h2", subsection: "h3", subsubsection: "h4" }[name];
        let num = "";
        if (!star && ctx.headNums.length > ctx.headIdx) num = ctx.headNums[ctx.headIdx];
        if (!star) ctx.headIdx++;
        return { html: "<" + tag + ">" + (num ? '<span class="secnum">' + esc(num) + "</span>" : "") + title + "</" + tag + ">", end: a.end };
      }
      case "textbf": case "mathbf": case "bm": case "boldsymbol": return one("b");
      case "textit": case "emph": case "textsl": case "mathit": return one("i");
      case "texttt": case "mathtt": case "code": case "lstinline": return one("code");
      case "underline": case "uline": case "ul": return one("u");
      case "textsc": return one("sc");
      case "sout": case "st": return one("s");
      case "textsuperscript": return one("sup");
      case "textsubscript": return one("sub");
      case "textsf": case "textrm": case "textnormal": case "textup": case "textmd": case "mbox": case "hbox": case "text": case "fbox": case "framebox":
      case "makebox": case "parbox": case "highlight": case "hl": case "foreignlanguage": case "textmanual": {
        const opt = name === "makebox" || name === "framebox" ? 2 : name === "parbox" ? 1 : 0;
        const skip = name === "parbox" || name === "foreignlanguage" ? 1 : 0;
        const a = readArgs(s, j, opt, 1 + skip);
        return { html: latex(a.args[skip] || "", ctx), end: a.end };
      }
      case "textcolor": case "colorbox": { const a = readArgs(s, j, 1, 2); return { html: '<span class="hl">' + latex(a.args[1] || "", ctx) + "</span>", end: a.end }; }
      case "fcolorbox": { const a = readArgs(s, j, 0, 3); return { html: latex(a.args[2] || "", ctx), end: a.end }; }
      case "raisebox": { const a = readArgs(s, j, 2, 2); return { html: latex(a.args[1] || "", ctx), end: a.end }; }
      case "resizebox": case "scalebox": case "rotatebox": case "adjustbox": {
        const n = name === "resizebox" ? 3 : 2; const a = readArgs(s, j, 1, n); return { html: latex(a.args[n - 1] || "", ctx), end: a.end };
      }
      case "texorpdfstring": { const a = readArgs(s, j, 0, 2); return { html: latex(a.args[0] || "", ctx), end: a.end }; }
      case "cite": case "citep": case "citet": case "citealp": case "citealt": case "citeauthor": case "citeyear": case "citeyearpar":
      case "Cite": case "Citep": case "Citet": case "parencite": case "textcite": case "autocite": case "footcite": case "citenum": case "smartcite": case "supercite": {
        if (s[j] === "*") j++;
        const a = readArgs(s, j, 2, 1);
        return { html: citeHTML(name, a.args[0] || "", a.opts, ctx), end: a.end };
      }
      case "ref": case "eqref": case "autoref": case "Autoref": case "cref": case "Cref": case "pageref": case "nameref": case "vref": case "Vref": case "subref": {
        if (s[j] === "*") j++;
        const a = readArgs(s, j, 0, 1);
        return { html: '<span class="ref">' + resolveRef(name, a.args[0] || "", ctx) + "</span>", end: a.end };
      }
      // 缩写宏包：\\ac{rl} → RL（定义由 LatexNames 从源码取出来）
      case "ac": case "Ac": case "acs": case "Acs": case "acl": case "Acl": case "acf": case "Acf": case "acp": case "Acp": case "acsp": case "Acsp":
      case "aclp": case "Aclp": case "acfp": case "Acfp": case "gls": case "Gls": case "glspl": case "Glspl":
      case "acrshort": case "acrshortpl": case "acrlong": case "acrlongpl": case "acrfull": case "acrfullpl": {
        if (s[j] === "*") j++;
        const a = readArgs(s, j, 0, 1), key = (a.args[0] || "").trim(), short = ctx.macros["\\ac{" + key + "}"];
        const many = /p$|pl$/.test(name) && ctx.lang !== "zh" ? "s" : "";
        return { html: latex(short !== undefined ? short : key, ctx) + many, end: a.end };
      }
      case "url": case "nolinkurl": { const a = readArgs(s, j, 0, 1); const u = a.args[0] || ""; return { html: '<a href="' + esc(u) + '">' + esc(u) + "</a>", end: a.end }; }
      case "href": { const a = readArgs(s, j, 0, 2); return { html: '<a href="' + esc(a.args[0] || "") + '">' + latex(a.args[1] || "", ctx) + "</a>", end: a.end }; }
      case "footnote": case "thanks": case "footnotetext": {
        const a = readArgs(s, j, 1, 1);
        return { html: '<span class="fn">' + latex(a.args[0] || "", ctx) + "</span>", end: a.end };
      }
      case "footnotemark": { const a = readArgs(s, j, 1, 0); return { html: "", end: a.end }; }
      case "caption": case "subcaption": {
        if (s[j] === "*") j++;
        const a = readArgs(s, j, 1, 1);
        return { html: '<div class="caption">' + latex(a.args[0] || "", ctx) + "</div>", end: a.end };
      }
      case "captionof": { const a = readArgs(s, j, 1, 2); return { html: '<div class="caption">' + latex(a.args[1] || "", ctx) + "</div>", end: a.end }; }
      case "includegraphics": {
        if (s[j] === "*") j++;
        const a = readArgs(s, j, 1, 1);
        const tag = imgTag(a.opts[0] || "", a.args[0] || "", ctx);
        return { html: tag && tag.indexOf('class="fig"') >= 0 ? '<span class="figwrap">' + tag + "</span>" : tag, end: a.end };
      }
      case "item": { const a = readArgs(s, j, 1, 0); return { html: "<br>• " + (a.opts[0] ? "<b>" + latex(a.opts[0], ctx) + "</b> " : ""), end: a.end }; }
      case "title": case "icmltitle": { const a = readArgs(s, j, 1, 1); return { html: '<h1 class="title">' + latex(a.args[0] || "", ctx) + "</h1>", end: a.end }; }
      case "author": case "affiliation": case "affil": case "institute": case "email": case "date": case "icmlauthor": case "icmlaffiliation": case "icmlcorrespondingauthor": {
        const n = name.startsWith("icml") ? (name === "icmlauthor" || name === "icmlaffiliation" || name === "icmlcorrespondingauthor" ? 2 : 1) : 1;
        const a = readArgs(s, j, 1, n); return { html: "", end: a.end };
      }
      case "def": case "gdef": case "edef": {
        let p = skipWS(s, j);
        if (s[p] === "\\") { p++; while (p < s.length && isLetter(s[p])) p++; }
        while (p < s.length && s[p] !== "{") p++;
        return { html: "", end: s[p] === "{" ? readGroup(s, p).end : p };
      }
      case "let": { const m = /^\s*\\[a-zA-Z@]+\s*=?\s*\\[a-zA-Z@]+/.exec(s.slice(j)); return { html: "", end: j + (m ? m[0].length : 0) }; }
      case "verb": {
        const d = s[j]; const e = s.indexOf(d, j + 1);
        return { html: "<code>" + esc(s.slice(j + 1, e < 0 ? s.length : e)) + "</code>", end: e < 0 ? s.length : e + 1 };
      }
    }
    if (SILENT[name]) {
      if (s[j] === "*") j++;
      const sp = SILENT[name];
      const a = readArgs(s, j, sp[0], sp[1]);
      return { html: "", end: a.end };
    }
    if (SYMBOLS[name] !== undefined && SYMBOLS[name] !== null) {
      let e = j;
      if (s[e] === "{" && s[e + 1] === "}") e += 2; else if (/^[A-Za-z]/.test(name) && s[e] === " ") e += 0;
      return { html: esc(SYMBOLS[name]), end: e };
    }
    if (ACCENTS[name] !== undefined) {
      const a = readArgs(s, j, 0, 1);
      const base = (a.args[0] || "").replace(/^\\/, "");
      return { html: esc((base || "") + ACCENTS[name]).normalize ? esc((base + ACCENTS[name]).normalize("NFC")) : esc(base), end: a.end };
    }
    if (FONT_SWITCH[name] !== undefined) return { html: "", end: j };
    // 用户宏（无参数的文本宏）
    const def = ctx.macros["\\" + name];
    if (def !== undefined && !/#\d/.test(def) && ctx.depth < 8) {
      ctx.depth++;
      const h = latex(def, ctx);
      ctx.depth--;
      let e = j;
      if (s[e] === "{" && s[e + 1] === "}") e += 2;
      return { html: h, end: e };
    }
    // 未知命令：如果带参数，显示参数内容
    let p = j;
    if (s[p] === "*") p++;
    if (s[p] === "{") { const g = readGroup(s, p); return { html: latex(g.content, ctx), end: g.end }; }
    return { html: "", end: j };
  }

  function latex(s, ctx) {
    if (!s) return "";
    let out = "";
    let i = 0;
    const n = s.length;
    const special = /[\\$\{\}~%`'\-\n&]/g;
    while (i < n) {
      special.lastIndex = i;
      const m = special.exec(s);
      const next = m ? m.index : n;
      if (next > i) { out += esc(s.slice(i, next)); i = next; if (i >= n) break; }
      const c = s[i];
      if (c === "\\") {
        const c2 = s[i + 1];
        if (c2 === undefined) { i++; continue; }
        if (isLetter(c2)) {
          let j = i + 1;
          while (j < n && isLetter(s[j])) j++;
          const name = s.slice(i + 1, j);
          const r = command(name, s, j, ctx);
          out += r.html;
          i = Math.max(r.end, j);
          // 命令后的空格在 TeX 中会被吞掉
          if (r.html === "" && s[i] === " ") i++;
          continue;
        }
        if (c2 === "[") { const e = s.indexOf("\\]", i + 2); if (e > 0) { out += '<div class="eq">' + mathHTML(s.slice(i + 2, e), true, ctx) + "</div>"; i = e + 2; continue; } }
        if (c2 === "(") { const e = s.indexOf("\\)", i + 2); if (e > 0) { out += mathHTML(s.slice(i + 2, e), false, ctx); i = e + 2; continue; } }
        if (c2 === "\\") { let e = i + 2; if (s[e] === "[") { const r = readOptional(s, e); if (r) e = r.end; } out += "<br>"; i = e; continue; }
        if ("%&#_${} ".includes(c2)) { out += esc(c2); i += 2; continue; }
        if (c2 === ",") { out += " "; i += 2; continue; }
        if (c2 === ";" || c2 === ":" || c2 === ">") { out += " "; i += 2; continue; }
        if (c2 === "!" || c2 === "/" || c2 === "-") { i += 2; continue; }
        if (ACCENTS[c2] !== undefined) {
          let j = i + 2, base = "";
          if (s[j] === "{") { const g = readGroup(s, j); base = g.content; j = g.end; } else { base = s[j] || ""; j++; }
          out += esc((base.replace(/^\\/, "") + ACCENTS[c2]).normalize("NFC"));
          i = j; continue;
        }
        out += esc(c2); i += 2; continue;
      }
      if (c === "$") {
        if (s[i + 1] === "$") { const e = s.indexOf("$$", i + 2); if (e > 0) { out += '<div class="eq">' + mathHTML(s.slice(i + 2, e), true, ctx) + "</div>"; i = e + 2; continue; } }
        const e = findInlineDollar(s, i + 1);
        if (e > 0) { out += mathHTML(s.slice(i + 1, e), false, ctx); i = e + 1; continue; }
        out += "$"; i++; continue;
      }
      if (c === "{") { const g = readGroup(s, i); out += renderGroup(g.content, ctx); i = g.end; continue; }
      if (c === "}") { i++; continue; }
      if (c === "~") { out += " "; i++; continue; }
      if (c === "%") { while (i < n && s[i] !== "\n") i++; continue; }
      if (c === "&") { out += " "; i++; continue; }
      if (c === "`") { if (s[i + 1] === "`") { out += "“"; i += 2; } else { out += "‘"; i++; } continue; }
      if (c === "'") { if (s[i + 1] === "'") { out += "”"; i += 2; } else { out += "’"; i++; } continue; }
      if (c === "-") {
        if (s.startsWith("---", i)) { out += "—"; i += 3; continue; }
        if (s.startsWith("--", i)) { out += "–"; i += 2; continue; }
        out += "-"; i++; continue;
      }
      if (c === "\n") {
        let j = i + 1;
        while (j < n && (s[j] === " " || s[j] === "\t")) j++;
        if (s[j] === "\n") { while (j < n && /\s/.test(s[j])) j++; out += '</p><p>'; i = j; continue; }
        out += " "; i++; continue;
      }
      out += esc(c); i++;
    }
    return out;
  }

  /// 计算章节编号（对原文、译文使用同一套编号）
  function computeHeadingNumbers(blocks) {
    let sec = 0, sub = 0, subsub = 0, appendix = false;
    for (const b of blocks) {
      const src = b.en || "";
      if (/\\appendix\b/.test(src)) { appendix = true; sec = 0; sub = 0; subsub = 0; }
      b.headNums = [];
      const re = /\\(section|subsection|subsubsection)(\*?)\s*(?:\[[^\]]*\])?\s*\{/g;
      let m;
      while ((m = re.exec(src))) {
        if (m[2] === "*") continue;
        if (m[1] === "section") { sec++; sub = 0; subsub = 0; b.headNums.push((appendix ? String.fromCharCode(64 + sec) : sec) + ""); }
        else if (m[1] === "subsection") { sub++; subsub = 0; b.headNums.push((appendix ? String.fromCharCode(64 + sec) : sec) + "." + sub); }
        else { subsub++; b.headNums.push((appendix ? String.fromCharCode(64 + sec) : sec) + "." + sub + "." + subsub); }
      }
    }
  }

  function preprocess(src) {
    return String(src || "")
      .replace(/\\(twocolumn|onecolumn)\s*\[\s*\{?/g, "")
      .replace(/^[ \t]*\}?[ \t]*\][ \t]*$/gm, "")
      .replace(/\\(twocolumn|onecolumn)\b/g, "");
  }

  window.LatexHTML = {
    render(src, opts) {
      const ctx = new Ctx(opts);
      const html = latex(preprocess(src), ctx);
      return "<p>" + html + "</p>";
    },
    computeHeadingNumbers,
  };
})();
