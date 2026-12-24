import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG: string = 'ShiyueDom';
const VOID_TAGS: string[] = [
  'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input',
  'link', 'meta', 'param', 'source', 'track', 'wbr'
];
export interface CssStep {
  text: string;
  directChild: boolean;
  nth: number;
  exclude: number;
}

export interface XPathResult {
  nodes: DomNode[];
  terminal: string;
}

export class DomNode {
  tag: string = '';
  attrs: Record<string, string> = {};
  children: DomNode[] = [];
  parent: DomNode | null = null;
  isText: boolean = false;
  text: string = '';

  constructor(tag: string = '', isText: boolean = false, text: string = '') {
    this.tag = tag;
    this.isText = isText;
    this.text = text;
  }

  attr(name: string): string {
    const key: string = name.toLowerCase();
    const value: string | undefined = this.attrs[key];
    return value === undefined ? '' : value;
  }

  hasAttr(name: string): boolean {
    return this.attrs[name.toLowerCase()] !== undefined;
  }

  textContent(): string {
    if (this.isText) {
      return this.text;
    }
    let out: string = '';
    for (let i: number = 0; i < this.children.length; i++) {
      out += this.children[i].textContent();
    }
    return out;
  }

  ownText(): string {
    let out: string = '';
    for (let i: number = 0; i < this.children.length; i++) {
      const child: DomNode = this.children[i];
      if (child.isText) {
        out += child.text;
      }
    }
    return out;
  }

  innerHtml(): string {
    let out: string = '';
    for (let i: number = 0; i < this.children.length; i++) {
      out += this.children[i].outerHtml();
    }
    return out;
  }

  outerHtml(): string {
    if (this.isText) {
      return LegadoDom.escapeHtml(this.text);
    }
    let out: string = `<${this.tag}`;
    const keys: string[] = Object.keys(this.attrs);
    for (let i: number = 0; i < keys.length; i++) {
      const key: string = keys[i];
      out += ` ${key}="${LegadoDom.escapeHtml(this.attrs[key])}"`;
    }
    out += '>';
    out += this.innerHtml();
    if (VOID_TAGS.indexOf(this.tag) < 0) {
      out += `</${this.tag}>`;
    }
    return out;
  }

  childIndex(): number {
    if (this.parent === null) {
      return 0;
    }
    for (let i: number = 0; i < this.parent.children.length; i++) {
      if (this.parent.children[i] === this) {
        return i;
      }
    }
    return 0;
  }
}

export class LegadoDom {
  static decodeEntities(raw: string): string {
    let out: string = raw;
    out = out.replace(/&nbsp;/gi, ' ');
    out = out.replace(/&amp;/gi, '&');
    out = out.replace(/&lt;/gi, '<');
    out = out.replace(/&gt;/gi, '>');
    out = out.replace(/&quot;/gi, '"');
    out = out.replace(/&apos;/gi, "'");
    out = out.replace(/&#x([0-9a-f]+);/gi, (match: string, hex: string): string => {
      try {
        return String.fromCharCode(parseInt(hex, 16));
      } catch (err) {
        return match;
      }
    });
    out = out.replace(/&#(\d+);/g, (match: string, dec: string): string => {
      try {
        return String.fromCharCode(parseInt(dec, 10));
      } catch (err) {
        return match;
      }
    });
    return out;
  }

  static escapeHtml(raw: string): string {
    return raw
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  static normalizeSpace(raw: string): string {
    return raw.replace(/\s+/g, ' ').trim();
  }

  static stripTags(raw: string): string {
    return raw
      .replace(/<script[\s\S]*?<\/script>/gi, '')
      .replace(/<style[\s\S]*?<\/style>/gi, '')
      .replace(/<br\s*\/?>/gi, '\n')
      .replace(/<\/(p|div|li|h[1-6]|tr)>/gi, '\n')
      .replace(/<[^>]+>/g, '')
      .replace(/&nbsp;/gi, ' ')
      .replace(/&amp;/gi, '&')
      .replace(/&lt;/gi, '<')
      .replace(/&gt;/gi, '>')
      .replace(/&quot;/gi, '"')
      .replace(/&#39;|&apos;/gi, "'");
  }

  static parseHtml(raw: string): DomNode {
    const root: DomNode = new DomNode('#root');
    const stack: DomNode[] = [root];
    let i: number = 0;
    const len: number = raw.length;
    while (i < len) {
      const lt: number = raw.indexOf('<', i);
      if (lt < 0) {
        LegadoDom.appendText(stack[stack.length - 1], raw.substring(i));
        break;
      }
      if (lt > i) {
        LegadoDom.appendText(stack[stack.length - 1], raw.substring(i, lt));
      }
      if (raw.substring(lt, lt + 4) === '<!--') {
        const end: number = raw.indexOf('-->', lt + 4);
        i = end < 0 ? len : end + 3;
        continue;
      }
      if (raw.substring(lt, lt + 3) === '<![' || raw.substring(lt, lt + 2) === '<?') {
        const end: number = raw.indexOf('>', lt + 2);
        i = end < 0 ? len : end + 1;
        continue;
      }
      const close: boolean = raw.substring(lt, lt + 2) === '</';
      let j: number = lt + (close ? 2 : 1);
      while (j < len && /[\s/>]/.test(raw.charAt(j))) {
        j++;
      }
      const nameStart: number = j;
      while (j < len && /[a-zA-Z0-9:_-]/.test(raw.charAt(j))) {
        j++;
      }
      const tag: string = raw.substring(nameStart, j).toLowerCase();
      if (tag.length === 0) {
        i = lt + 1;
        continue;
      }
      const gt: number = LegadoDom.findTagEnd(raw, j);
      const inner: string = raw.substring(j, gt);
      i = gt + 1;
      if (close) {
        for (let k: number = stack.length - 1; k >= 1; k--) {
          if (stack[k].tag === tag) {
            stack.splice(k);
            break;
          }
        }
        continue;
      }
      const parent: DomNode = stack[stack.length - 1];
      if (tag === 'script' || tag === 'style') {
        const endTag: string = `</${tag}`;
        const endIdx: number = raw.toLowerCase().indexOf(endTag, i);
        if (endIdx >= 0) {
          const closeEnd: number = raw.indexOf('>', endIdx);
          i = closeEnd < 0 ? len : closeEnd + 1;
        } else {
          i = len;
        }
        continue;
      }
      const node: DomNode = new DomNode(tag);
      node.attrs = LegadoDom.parseAttrs(inner);
      node.parent = parent;
      parent.children.push(node);
      const selfClose: boolean = inner.replace(/\s+$/, '').endsWith('/') || VOID_TAGS.indexOf(tag) >= 0;
      if (!selfClose) {
        stack.push(node);
      }
    }
    return root;
  }

  private static findTagEnd(raw: string, from: number): number {
    let quote: string = '';
    for (let i: number = from; i < raw.length; i++) {
      const ch: string = raw.charAt(i);
      if (quote.length > 0) {
        if (ch === quote) {
          quote = '';
        }
      } else if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === '>') {
        return i;
      }
    }
    return raw.length - 1;
  }

  private static parseAttrs(part: string): Record<string, string> {
    const attrs: Record<string, string> = {};
    const regex: RegExp = /([\w:.-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?/g;
    let match: RegExpExecArray | null = regex.exec(part);
    while (match !== null) {
      const key: string = match[1].toLowerCase();
      const value: string = match[2] ?? (match[3] ?? (match[4] ?? ''));
      attrs[key] = LegadoDom.decodeEntities(value);
      match = regex.exec(part);
    }
    return attrs;
  }

  private static appendText(parent: DomNode, text: string): void {
    if (text.length === 0) {
      return;
    }
    const node: DomNode = new DomNode('', true, LegadoDom.decodeEntities(text));
    node.parent = parent;
    parent.children.push(node);
  }

  static descendants(root: DomNode): DomNode[] {
    const out: DomNode[] = [];
    for (let i: number = 0; i < root.children.length; i++) {
      const child: DomNode = root.children[i];
      if (!child.isText) {
        out.push(child);
      }
      LegadoDom.collectDescendants(child, out);
    }
    return out;
  }

  private static collectDescendants(node: DomNode, out: DomNode[]): void {
    for (let i: number = 0; i < node.children.length; i++) {
      const child: DomNode = node.children[i];
      if (!child.isText) {
        out.push(child);
      }
      LegadoDom.collectDescendants(child, out);
    }
  }

  static directChildren(root: DomNode): DomNode[] {
    const out: DomNode[] = [];
    for (let i: number = 0; i < root.children.length; i++) {
      if (!root.children[i].isText) {
        out.push(root.children[i]);
      }
    }
    return out;
  }

  static splitTopLevel(raw: string, sep: string): string[] {
    const out: string[] = [];
    let start: number = 0;
    let bracket: number = 0;
    let paren: number = 0;
    let brace: number = 0;
    let quote: string = '';
    let i: number = 0;
    while (i < raw.length) {
      const ch: string = raw.charAt(i);
      if (quote.length > 0) {
        if (ch === '\\') {
          i += 2;
          continue;
        }
        if (ch === quote) {
          quote = '';
        }
        i++;
        continue;
      }
      if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === '[') {
        bracket++;
      } else if (ch === ']') {
        bracket = Math.max(0, bracket - 1);
      } else if (ch === '(') {
        paren++;
      } else if (ch === ')') {
        paren = Math.max(0, paren - 1);
      } else if (ch === '{') {
        brace++;
      } else if (ch === '}') {
        brace = Math.max(0, brace - 1);
      } else if (bracket === 0 && paren === 0 && brace === 0 && raw.startsWith(sep, i)) {
        out.push(raw.substring(start, i));
        i += sep.length;
        start = i;
        continue;
      }
      i++;
    }
    out.push(raw.substring(start));
    return out;
  }

  /**
   * Legado JSOUP 默认规则单段求值：class./tag./id./text./children 与索引后缀。
   * 真实书源绝大多数列表/字段规则使用这套语法，而非标准 CSS 选择器。
   */
  static queryDefault(root: DomNode, selector: string): DomNode[] {
    let expr: string = selector.trim();
    if (expr.length === 0) {
      const empty: DomNode[] = [];
      return empty;
    }
    let indexSpec: string = '';
    let bracketMode: boolean = false;
    const bracket: RegExpExecArray | null = /\[([\d,:\-]+)\]$/.exec(expr);
    if (bracket !== null) {
      indexSpec = bracket[1];
      bracketMode = true;
      expr = expr.substring(0, expr.length - bracket[0].length);
    }
    const tail: RegExpExecArray | null = /(!-?\d+|\.-?\d+(?::\d+)*)$/.exec(expr);
    if (tail !== null && expr.indexOf('.') > 0) {
      indexSpec = tail[1].startsWith('!') ? tail[1] : tail[1].substring(1);
      expr = expr.substring(0, expr.length - tail[0].length);
    }
    const parts: string[] = expr.split('.');
    const type: string = parts[0].toLowerCase();
    const names: string[] = parts.slice(1);
    if (type === 'children') {
      return LegadoDom.applyIndex(LegadoDom.directChildren(root), indexSpec, bracketMode);
    }
    const pool: DomNode[] = LegadoDom.descendants(root);
    const matched: DomNode[] = [];
    for (let i: number = 0; i < pool.length; i++) {
      const node: DomNode = pool[i];
      let ok: boolean = false;
      if (type === 'tag') {
        ok = names.length > 0 && node.tag === names[0].toLowerCase();
      } else if (type === 'id') {
        ok = names.length > 0 && node.attr('id') === names.join('.');
      } else if (type === 'class') {
        const cls: string[] = node.attr('class').split(/\s+/);
        ok = names.length > 0;
        for (let n: number = 0; n < names.length; n++) {
          if (cls.indexOf(names[n]) < 0) {
            ok = false;
            break;
          }
        }
      } else if (type === 'text') {
        ok = names.length > 0 && node.textContent().indexOf(names.join('.')) >= 0;
      }
      if (ok) {
        matched.push(node);
      }
    }
    return LegadoDom.applyIndex(matched, indexSpec, bracketMode);
  }

  /** 对节点列表应用 Legado 索引规格：!N 排除、[1,3:-1:2] 区间、.0:3 索引列表 */
  static applyIndex(nodes: DomNode[], spec: string, bracketMode: boolean = false): DomNode[] {
    if (spec.length === 0) {
      return nodes;
    }
    const out: DomNode[] = [];
    if (spec.startsWith('!')) {
      let exclude: number = parseInt(spec.substring(1), 10);
      if (exclude < 0) {
        exclude = nodes.length + exclude;
      }
      for (let i: number = 0; i < nodes.length; i++) {
        if (i !== exclude) {
          out.push(nodes[i]);
        }
      }
      return out;
    }
    const parts: string[] = spec.split(',');
    for (let p: number = 0; p < parts.length; p++) {
      const part: string = parts[p].trim();
      if (part.length === 0) {
        continue;
      }
      const range: RegExpExecArray | null = /^(-?\d*):(-?\d*)(?::(-?\d+))?$/.exec(part);
      if (bracketMode && range !== null) {
        let start: number = range[1].length > 0 ? parseInt(range[1], 10) : 0;
        let end: number = range[2].length > 0 ? parseInt(range[2], 10) : nodes.length - 1;
        if (start < 0) {
          start = nodes.length + start;
        }
        if (end < 0) {
          end = nodes.length + end;
        }
        const step: number = range[3] !== undefined ? parseInt(range[3], 10) : 1;
        if (step !== 0) {
          for (let i: number = start; step > 0 ? i <= end : i >= end; i += step) {
            if (i >= 0 && i < nodes.length && out.indexOf(nodes[i]) < 0) {
              out.push(nodes[i]);
            }
          }
        }
        continue;
      }
      const sub: string[] = part.indexOf(':') >= 0 ? part.split(':') : [part];
      for (let s: number = 0; s < sub.length; s++) {
        const idx: number = Number(sub[s]);
        if (!isNaN(idx)) {
          const real: number = idx < 0 ? nodes.length + idx : idx;
          if (real >= 0 && real < nodes.length && out.indexOf(nodes[real]) < 0) {
            out.push(nodes[real]);
          }
        }
      }
    }
    return out;
  }

  /** CSS 选择器求值：支持 tag/.class/#id/[attr=val]、空格后代、> 子代、逗号分组、.N/!N 索引后缀 */
  static queryCss(root: DomNode, selector: string): DomNode[] {
    let selected: DomNode[] = [];
    const groups: string[] = LegadoDom.splitTopLevel(selector, ',');
    for (let g: number = 0; g < groups.length; g++) {
      const group: string = groups[g].trim();
      if (group.length === 0) {
        continue;
      }
      const steps: CssStep[] = LegadoDom.parseCssSteps(group);
      let current: DomNode[] = [root];
      for (let s: number = 0; s < steps.length; s++) {
        const step: CssStep = steps[s];
        const next: DomNode[] = [];
        for (let c: number = 0; c < current.length; c++) {
          const pool: DomNode[] = step.directChild
            ? LegadoDom.directChildren(current[c])
            : LegadoDom.descendants(current[c]);
          for (let p: number = 0; p < pool.length; p++) {
            if (LegadoDom.matchCompound(pool[p], step.text)) {
              next.push(pool[p]);
            }
          }
        }
        if (step.exclude >= 0) {
          const kept: DomNode[] = [];
          for (let n: number = 0; n < next.length; n++) {
            if (n !== step.exclude) {
              kept.push(next[n]);
            }
          }
          current = kept;
        } else if (step.nth >= 0) {
          const kept: DomNode[] = [];
          for (let n: number = 0; n < next.length; n++) {
            if (n === step.nth) {
              kept.push(next[n]);
            }
          }
          current = kept;
        } else {
          current = next;
        }
      }
      for (let k: number = 0; k < current.length; k++) {
        if (selected.indexOf(current[k]) < 0) {
          selected.push(current[k]);
        }
      }
    }
    return selected;
  }

  private static parseCssSteps(group: string): CssStep[] {
    const steps: CssStep[] = [];
    let buf: string = '';
    let bracket: number = 0;
    let directChild: boolean = false;
    for (let i: number = 0; i < group.length; i++) {
      const ch: string = group.charAt(i);
      if (ch === '[') {
        bracket++;
      } else if (ch === ']') {
        bracket = Math.max(0, bracket - 1);
      }
      if (bracket === 0 && (ch === ' ' || ch === '>')) {
        const step: CssStep | null = LegadoDom.buildStep(buf.trim(), directChild);
        if (step !== null) {
          steps.push(step);
        }
        buf = '';
        directChild = ch === '>';
        while (i + 1 < group.length && group.charAt(i + 1) === ' ') {
          i++;
        }
        continue;
      }
      buf += ch;
    }
    const last: CssStep | null = LegadoDom.buildStep(buf.trim(), directChild);
    if (last !== null) {
      steps.push(last);
    }
    return steps;
  }

  private static buildStep(raw: string, directChild: boolean): CssStep | null {
    if (raw.length === 0) {
      return null;
    }
    const step: CssStep = { text: raw, directChild: directChild, nth: -1, exclude: -1 };
    // Jsoup :eq(n) / :lt(n) / :gt(n)，Legado 书源常见于 @css: 规则
    const eqMatch: RegExpExecArray | null = /:(eq|lt|gt)\((-?\d+)\)$/.exec(raw);
    if (eqMatch !== null) {
      const n: number = parseInt(eqMatch[2], 10);
      if (eqMatch[1] === 'eq' && n >= 0) {
        step.nth = n;
      }
      step.text = raw.substring(0, raw.length - eqMatch[0].length);
      return step.text.length > 0 ? step : null;
    }
    const nthMatch: RegExpExecArray | null = /!(-?\d+)$/.exec(raw);
    if (nthMatch !== null) {
      step.exclude = parseInt(nthMatch[1], 10);
      step.text = raw.substring(0, raw.length - nthMatch[0].length);
      return step.text.length > 0 ? step : null;
    }
    const dotMatch: RegExpExecArray | null = /\.(\d+)$/.exec(raw);
    if (dotMatch !== null && /^[a-zA-Z0-9_.\-[\]="#*>: ]+$/.test(raw)) {
      step.nth = parseInt(dotMatch[1], 10);
      step.text = raw.substring(0, raw.length - dotMatch[0].length);
      return step.text.length > 0 ? step : null;
    }
    return step;
  }

  private static matchCompound(node: DomNode, compound: string): boolean {
    if (compound === '*' || compound.length === 0) {
      return true;
    }
    const tokens: string[] = [];
    let buf: string = '';
    let bracket: number = 0;
    let quote: string = '';
    for (let i: number = 0; i < compound.length; i++) {
      const ch: string = compound.charAt(i);
      if (quote.length > 0) {
        buf += ch;
        if (ch === quote) {
          quote = '';
        }
        continue;
      }
      if (ch === '"' || ch === "'") {
        quote = ch;
        buf += ch;
        continue;
      }
      if (ch === '[') {
        bracket++;
        buf += ch;
        continue;
      }
      if (ch === ']') {
        bracket = Math.max(0, bracket - 1);
        buf += ch;
        continue;
      }
      if (bracket === 0 && (ch === '.' || ch === '#' || ch === '[')) {
        if (buf.length > 0) {
          tokens.push(buf);
        }
        buf = ch;
        continue;
      }
      buf += ch;
    }
    if (buf.length > 0) {
      tokens.push(buf);
    }
    for (let i: number = 0; i < tokens.length; i++) {
      const token: string = tokens[i];
      if (token.startsWith('#')) {
        if (node.attr('id') !== token.substring(1)) {
          return false;
        }
      } else if (token.startsWith('.')) {
        const cls: string = token.substring(1);
        const attr: string = node.attr('class');
        if (attr.length === 0) {
          return false;
        }
        const parts: string[] = attr.split(/\s+/);
        if (parts.indexOf(cls) < 0) {
          return false;
        }
      } else if (token.startsWith('[')) {
        if (!LegadoDom.matchAttrSelector(node, token.substring(1, token.length - 1))) {
          return false;
        }
      } else {
        if (node.tag !== token.toLowerCase()) {
          return false;
        }
      }
    }
    return true;
  }

  private static matchAttrSelector(node: DomNode, expr: string): boolean {
    const m: RegExpExecArray | null = /^([\w:.-]+)\s*(?:([*^$~|]?=)\s*(?:"([^"]*)"|'([^']*)'|([^\]]+)))?$/.exec(expr.trim());
    if (m === null) {
      return false;
    }
    const key: string = m[1].toLowerCase();
    if (m[2] === undefined) {
      return node.hasAttr(key);
    }
    const expected: string = m[3] ?? (m[4] ?? (m[5] ?? '')).trim();
    const actual: string = node.attr(key);
    if (m[2] === '=') {
      return actual === expected;
    }
    if (m[2] === '*=') {
      return actual.indexOf(expected) >= 0;
    }
    if (m[2] === '^=') {
      return actual.startsWith(expected);
    }
    if (m[2] === '$=') {
      return actual.endsWith(expected);
    }
    if (m[2] === '~=') {
      return actual.split(/\s+/).indexOf(expected) >= 0;
    }
    if (m[2] === '|=') {
      return actual === expected || actual.startsWith(`${expected}-`);
    }
    return false;
  }

  static cssValue(node: DomNode, terminal: string): string {
    const key: string = terminal.toLowerCase();
    if (key === 'text') {
      return LegadoDom.normalizeSpace(node.textContent());
    }
    if (key === 'owntext') {
      return LegadoDom.normalizeSpace(node.ownText());
    }
    if (key === 'textnodes') {
      const parts: string[] = [];
      for (let i: number = 0; i < node.children.length; i++) {
        if (node.children[i].isText) {
          const t: string = LegadoDom.normalizeSpace(node.children[i].text);
          if (t.length > 0) {
            parts.push(t);
          }
        }
      }
      return parts.join('\n');
    }
    if (key === 'html') {
      const cleaned: string = node.innerHtml()
        .replace(/<script[\s\S]*?<\/script>/gi, '')
        .replace(/<style[\s\S]*?<\/style>/gi, '');
      return cleaned.trim();
    }
    if (key === 'outerhtml' || key === 'all') {
      return node.outerHtml();
    }
    return node.attr(key);
  }

  /** XPath 常用子集求值：//tag、/tag、@attr、text()、谓词与 contains/starts-with */
  static queryXPath(root: DomNode, expr: string): string[] {
    return LegadoDom.xpathValues(LegadoDom.evalXPathResult(root, expr));
  }

  /** 返回 XPath 命中的节点与终端，供列表规则保留元素上下文 */
  static evalXPathResult(root: DomNode, expr: string): XPathResult {
    const result: XPathResult = { nodes: [], terminal: '' };
    const groups: string[] = LegadoDom.splitTopLevel(expr, '|');
    for (let g: number = 0; g < groups.length; g++) {
      const path: string = groups[g].trim();
      if (path.length === 0) {
        continue;
      }
      const rawSteps: string[] = path.split('/');
      let nodes: DomNode[] = [root];
      let descendant: boolean = false;
      let terminal: string = '';
      for (let s: number = 0; s < rawSteps.length; s++) {
        const piece: string = rawSteps[s];
        if (piece === '') {
          if (s === 0) {
            descendant = true;
          } else if (s === rawSteps.length - 1) {
            descendant = true;
          }
          continue;
        }
        if (piece.startsWith('@')) {
          terminal = piece.substring(1);
          continue;
        }
        if (piece === 'text()') {
          terminal = 'text()';
          continue;
        }
        if (piece === '.') {
          continue;
        }
        const bracket: number = piece.indexOf('[');
        const tag: string = (bracket >= 0 ? piece.substring(0, bracket) : piece).toLowerCase();
        const predicate: string = bracket >= 0 ? piece.substring(bracket + 1, piece.lastIndexOf(']')) : '';
        const next: DomNode[] = [];
        for (let c: number = 0; c < nodes.length; c++) {
          const pool: DomNode[] = descendant || s === 0
            ? LegadoDom.descendants(nodes[c])
            : LegadoDom.directChildren(nodes[c]);
          for (let p: number = 0; p < pool.length; p++) {
            const node: DomNode = pool[p];
            if ((tag === '*' || node.tag === tag) && LegadoDom.matchPredicate(node, predicate)) {
              next.push(node);
            }
          }
        }
        nodes = next;
        descendant = false;
      }
      if (terminal.length > 0) {
        result.terminal = terminal;
      }
      for (let n: number = 0; n < nodes.length; n++) {
        if (result.nodes.indexOf(nodes[n]) < 0) {
          result.nodes.push(nodes[n]);
        }
      }
    }
    return result;
  }

  /** 节点与取值结果一一对应，保证 RuleItem.node 能正确对齐 */
  static xpathValues(result: XPathResult): string[] {
    const out: string[] = [];
    for (let n: number = 0; n < result.nodes.length; n++) {
      const node: DomNode = result.nodes[n];
      if (result.terminal === 'text()' || result.terminal.length === 0) {
        out.push(LegadoDom.normalizeSpace(node.textContent()));
      } else {
        out.push(node.attr(result.terminal));
      }
    }
    return out;
  }

  private static matchPredicate(node: DomNode, predicate: string): boolean {
    if (predicate.length === 0) {
      return true;
    }
    const num: number = Number(predicate);
    if (!isNaN(num) && num >= 1) {
      return true;
    }
    const contains: RegExpExecArray | null = /^contains\((\@[\w:.-]+)\s*,\s*['"]([^'"]*)['"]\)$/.exec(predicate);
    if (contains !== null) {
      return node.attr(contains[1].substring(1)).indexOf(contains[2]) >= 0;
    }
    const starts: RegExpExecArray | null = /^starts-with\((\@[\w:.-]+)\s*,\s*['"]([^'"]*)['"]\)$/.exec(predicate);
    if (starts !== null) {
      return node.attr(starts[1].substring(1)).startsWith(starts[2]);
    }
    const eq: RegExpExecArray | null = /^(\@[\w:.-]+)\s*=\s*['"]([^'"]*)['"]$/.exec(predicate);
    if (eq !== null) {
      return node.attr(eq[1].substring(1)) === eq[2];
    }
    return true;
  }
}
