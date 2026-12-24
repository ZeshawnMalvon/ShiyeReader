import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { DomNode, LegadoDom, XPathResult } from './LegadoDom';

export interface ReplaceSpec {
  base: string;
  pattern: string;
  replacement: string;
  once: boolean;
}

const TAG: string = 'ShiyueRule';

export interface RuleItem {
  text: string;
  json: Object | null;
  groups: string[];
  node: DomNode | null;
}

export interface RuleVars {
  values: Record<string, string>;
}

export interface UrlRequest {
  url: string;
  method: string;
  body: string;
  headers: Record<string, string>;
  charset: string;
}

export class RuleInput {
  content: string = '';
  dom: DomNode | null = null;
  json: Object | null = null;
  item: RuleItem | null = null;

  static of(content: string, item: RuleItem | null = null): RuleInput {
    const input: RuleInput = new RuleInput();
    input.content = content;
    input.item = item;
    return input;
  }

  isJson(): boolean {
    if (this.json !== null) {
      return true;
    }
    const trimmed: string = this.content.trim();
    if (trimmed.length === 0 || (trimmed.charAt(0) !== '{' && trimmed.charAt(0) !== '[')) {
      return false;
    }
    try {
      this.json = JSON.parse(trimmed) as Object;
      return true;
    } catch (err) {
      return false;
    }
  }

  getDom(): DomNode {
    if (this.dom === null) {
      this.dom = LegadoDom.parseHtml(this.content);
    }
    return this.dom as DomNode;
  }
}

export class LegadoRule {
  static newVars(): RuleVars {
    const vars: RuleVars = { values: {} };
    return vars;
  }

  static hasJs(raw: string | undefined): boolean {
    if (raw === undefined || raw.length === 0) {
      return false;
    }
    return raw.indexOf('@js:') >= 0 || raw.indexOf('<js>') >= 0 ||
      raw.indexOf('jsLib') >= 0 || raw.indexOf('webJs') >= 0;
  }

  static fillTemplate(raw: string, vars: RuleVars, encodeKey: boolean = false): string {
    let out: string = raw;
    const key: string = vars.values['key'] ?? '';
    const encodedKey: string = encodeKey ? LegadoRule.encodeKeyword(key, vars.values['charset'] ?? '') : key;
    out = out.replace(/\{\{key\}\}|\{key\}/g, encodedKey);
    out = out.replace(/\{\{searchPage\}\}/g, vars.values['searchPage'] ?? '1');
    out = out.replace(/\{\{page\}\}/g, vars.values['page'] ?? '1');
    out = out.replace(/\{\{([^{}]+)\}\}/g, (match: string, name: string): string => {
      const keyName: string = name.trim();
      const value: string | undefined = vars.values[keyName];
      if (value !== undefined) {
        return value;
      }
      // Legado 中 {{}} 内默认按 JS 表达式执行，这里用受限求值器覆盖常见写法
      return LegadoRule.evalExpression(keyName, vars);
    });
    return out;
  }

  /** {{}} 内表达式的受限求值，不执行任意脚本 */
  static evalExpression(expr: string, vars: RuleVars): string {
    const parser: ExprParser = new ExprParser(expr, vars);
    return parser.evaluate();
  }

  static encodeKeyword(keyword: string, charset: string): string {
    const lower: string = charset.toLowerCase();
    try {
      if (lower === 'gbk' || lower === 'gb2312' || lower === 'gb18030') {
        const encoder: util.TextEncoder = new util.TextEncoder('gbk');
        const bytes: Uint8Array = encoder.encodeInto(keyword);
        let hex: string = '';
        for (let i: number = 0; i < bytes.length; i++) {
          const h: string = bytes[i].toString(16).toUpperCase();
          hex += '%' + (h.length < 2 ? `0${h}` : h);
        }
        return hex;
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'gbk encode failed, fallback utf8');
    }
    return encodeURIComponent(keyword);
  }

  static parseUrl(raw: string, vars: RuleVars): UrlRequest {
    let spec: string = raw.trim();
    const pageListMatch: RegExpExecArray | null = /^<(.+)>$/.exec(spec);
    if (pageListMatch !== null) {
      const pages: string[] = pageListMatch[1].split(',');
      const page: number = Math.max(1, Number(vars.values['page'] ?? '1') || 1);
      spec = pages[Math.min(page - 1, pages.length - 1)].trim();
    }
    const opt: UrlRequest = {
      url: '',
      method: 'GET',
      body: '',
      headers: {},
      charset: ''
    };
    const comma: number = LegadoRule.findOptionComma(spec);
    let optionRaw: string = '';
    if (comma >= 0) {
      optionRaw = spec.substring(comma + 1).trim();
      spec = spec.substring(0, comma).trim();
    }
    // 先解析 UrlOption 拿到 charset，再替换 {{key}}，否则 GBK 站点关键词会被错误地按 UTF-8 编码
    if (optionRaw.length > 0) {
      let decoded: string = optionRaw;
      if (decoded.startsWith('%')) {
        try {
          decoded = decodeURIComponent(decoded);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'decode url option failed');
        }
      }
      const loose: string = LegadoRule.normalizeJsonLoose(decoded);
      try {
        const obj: Record<string, Object> = JSON.parse(loose) as Record<string, Object>;
        const method: Object | undefined = obj['method'];
        if (typeof method === 'string') {
          opt.method = (method as string).toUpperCase() === 'POST' ? 'POST' : 'GET';
        }
        const charset: Object | undefined = obj['charset'];
        if (typeof charset === 'string') {
          opt.charset = charset as string;
          vars.values['charset'] = opt.charset;
        }
        const body: Object | undefined = obj['body'];
        if (typeof body === 'string') {
          // body 里的 {{key}} 同样要按书源 charset 编码（POST 表单常见于老站点）
          opt.body = LegadoRule.fillTemplate(body as string, vars, true);
        } else if (body !== undefined && body !== null) {
          opt.body = JSON.stringify(body);
          opt.headers['Content-Type'] = 'application/json';
        }
        const headerVal: Object | undefined = obj['headers'];
        if (typeof headerVal === 'string') {
          LegadoRule.mergeHeaders(opt.headers, LegadoRule.normalizeJsonLoose(headerVal as string));
        } else if (headerVal !== undefined && headerVal !== null) {
          LegadoRule.mergeHeaders(opt.headers, JSON.stringify(headerVal));
        }
      } catch (err) {
        hilog.warn(0x0000, TAG, 'parse url option failed');
      }
    }
    opt.url = LegadoRule.fillTemplate(spec, vars, true);
    return opt;
  }

  private static findOptionComma(spec: string): number {
    let bracket: number = 0;
    let paren: number = 0;
    let quote: string = '';
    for (let i: number = 0; i < spec.length; i++) {
      const ch: string = spec.charAt(i);
      if (quote.length > 0) {
        if (ch === '\\') {
          i++;
          continue;
        }
        if (ch === quote) {
          quote = '';
        }
        continue;
      }
      if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === '[' || ch === '{') {
        bracket++;
      } else if (ch === ']' || ch === '}') {
        bracket = Math.max(0, bracket - 1);
      } else if (ch === '(') {
        paren++;
      } else if (ch === ')') {
        paren = Math.max(0, paren - 1);
      } else if (ch === ',' && bracket === 0 && paren === 0) {
        let next: number = i + 1;
        while (next < spec.length && /\s/.test(spec.charAt(next))) {
          next++;
        }
        if (spec.charAt(next) === '{') {
          return i;
        }
      }
    }
    return -1;
  }

  private static normalizeJsonLoose(raw: string): string {
    let out: string = raw.replace(/\/\/[^\n]*/g, '').replace(/\/\*[\s\S]*?\*\//g, '');
    out = out.replace(/([{,]\s*)([a-zA-Z_$][\w$]*)\s*:/g, '$1"$2":');
    return out;
  }

  private static mergeHeaders(target: Record<string, string>, json: string): void {
    try {
      const obj: Record<string, Object> = JSON.parse(LegadoRule.normalizeJsonLoose(json)) as Record<string, Object>;
      const keys: string[] = Object.keys(obj);
      for (let i: number = 0; i < keys.length; i++) {
        const value: Object = obj[keys[i]];
        if (value !== undefined && value !== null) {
          target[keys[i]] = String(value);
        }
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'parse headers failed');
    }
  }

  /** 列表规则求值：bookList / chapterList */
  static evalList(rule: string | undefined, content: string, vars: RuleVars): RuleItem[] {
    if (rule === undefined || rule.trim().length === 0) {
      return [];
    }
    return LegadoRule.evalSegments(rule, RuleInput.of(content), vars, true);
  }

  /** 字段规则求值：name / author / bookUrl / chapterName / chapterUrl / content */
  static evalField(rule: string | undefined, input: RuleInput, vars: RuleVars): string[] {
    if (rule === undefined || rule.trim().length === 0) {
      return [];
    }
    const items: RuleItem[] = LegadoRule.evalSegments(rule, input, vars, false);
    const out: string[] = [];
    for (let i: number = 0; i < items.length; i++) {
      out.push(items[i].text);
    }
    return out;
  }

  private static joinValues(target: RuleItem[], values: RuleItem[], op: string): void {
    if (op === '&&') {
      for (let i: number = 0; i < values.length; i++) {
        target.push(values[i]);
      }
    } else if (op === '%%') {
      const max: number = Math.max(target.length, values.length);
      const merged: RuleItem[] = [];
      for (let i: number = 0; i < max; i++) {
        if (i < target.length) {
          merged.push(target[i]);
        }
        if (i < values.length) {
          merged.push(values[i]);
        }
      }
      target.splice(0, target.length);
      for (let i: number = 0; i < merged.length; i++) {
        target.push(merged[i]);
      }
    } else {
      if (target.length === 0) {
        for (let i: number = 0; i < values.length; i++) {
          target.push(values[i]);
        }
      }
    }
  }

  private static evalSegments(rule: string, input: RuleInput, vars: RuleVars, isList: boolean): RuleItem[] {
    const op: string = LegadoRule.firstOperator(rule);
    if (op.length > 0) {
      const idx: number = rule.indexOf(op);
      const left: string = rule.substring(0, idx);
      const right: string = rule.substring(idx + op.length);
      const result: RuleItem[] = LegadoRule.evalSegments(left, input, vars, isList);
      LegadoRule.joinValues(result, LegadoRule.evalSegments(right, input, vars, isList), op);
      return result;
    }
    return LegadoRule.evalSingle(rule, input, vars, isList);
  }

  private static firstOperator(rule: string): string {
    let bracket: number = 0;
    let paren: number = 0;
    let brace: number = 0;
    let quote: string = '';
    let inJs: boolean = false;
    for (let i: number = 0; i < rule.length; i++) {
      const ch: string = rule.charAt(i);
      if (rule.substring(i, i + 4) === '<js>') {
        inJs = true;
      }
      if (rule.substring(i, i + 5) === '</js>') {
        inJs = false;
      }
      if (inJs) {
        continue;
      }
      if (quote.length > 0) {
        if (ch === '\\') {
          i++;
          continue;
        }
        if (ch === quote) {
          quote = '';
        }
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
      } else if (bracket === 0 && paren === 0 && brace === 0) {
        if (rule.substring(i, i + 2) === '&&' || rule.substring(i, i + 2) === '||' ||
          rule.substring(i, i + 2) === '%%') {
          return rule.substring(i, i + 2);
        }
      }
    }
    return '';
  }

  private static evalSingle(rule: string, input: RuleInput, vars: RuleVars, isList: boolean): RuleItem[] {
    let expr: string = rule.trim();
    let reverse: boolean = false;
    // '-' 前缀表示列表倒置，'+' 前缀表示列表规则启用 AllInOne 正则
    if (expr.startsWith('-')) {
      reverse = true;
      expr = expr.substring(1).trim();
    } else if (expr.startsWith('+') && isList) {
      const rest: string = expr.substring(1).trim();
      expr = rest.startsWith(':') ? rest : ':' + rest;
    }
    if (expr.length === 0 || LegadoRule.hasJs(expr)) {
      if (LegadoRule.hasJs(expr)) {
        hilog.warn(0x0000, TAG, 'skip JS rule: %{public}s', expr.substring(0, 60));
      }
      return [];
    }
    expr = LegadoRule.extractPut(expr, input, vars);
    const replace: ReplaceSpec | null = LegadoRule.extractReplace(expr);
    if (replace !== null) {
      expr = replace.base;
    }
    let items: RuleItem[];
    if (replace !== null && expr.length === 0) {
      // 独立 ## 净化规则等价于 all##正则##替换，作用于当前整段内容
      const source: string = input.item !== null ? input.item.text : input.content;
      items = [LegadoRule.textItem(source)];
    } else {
      items = LegadoRule.evalBase(expr, input, vars, isList);
    }
    if (replace !== null) {
      items = LegadoRule.applyReplace(items, replace, vars);
    }
    if (reverse) {
      items.reverse();
    }
    return items;
  }

  private static extractPut(expr: string, input: RuleInput, vars: RuleVars): string {
    const regex: RegExp = /@put:\{([^{}]*)\}/g;
    const actions: string[] = [];
    let match: RegExpExecArray | null = regex.exec(expr);
    while (match !== null) {
      actions.push(match[1].trim());
      match = regex.exec(expr);
    }
    if (actions.length === 0) {
      return expr;
    }
    const base: string = expr.replace(regex, '').trim();
    const current: string[] = base.length > 0 ? LegadoRule.evalField(base, input, vars) : [];
    for (let i: number = 0; i < actions.length; i++) {
      const body: string = actions[i];
      const colon: number = body.indexOf(':');
      if (colon > 0) {
        const name: string = body.substring(0, colon).trim().replace(/^"|"$/g, '');
        const subRule: string = body.substring(colon + 1).trim();
        const found: string[] = LegadoRule.evalField(subRule, input, vars);
        if (found.length > 0) {
          vars.values[name] = found[0];
        }
      } else if (body.startsWith('"')) {
        try {
          const obj: Record<string, Object> = JSON.parse(`{${body}}`) as Record<string, Object>;
          const keys: string[] = Object.keys(obj);
          for (let k: number = 0; k < keys.length; k++) {
            const found: string[] = LegadoRule.evalField(String(obj[keys[k]]), input, vars);
            if (found.length > 0) {
              vars.values[keys[k]] = found[0];
            }
          }
        } catch (err) {
          hilog.warn(0x0000, TAG, 'parse @put object failed');
        }
      } else if (body.length > 0 && current.length > 0) {
        vars.values[body] = current[0];
      }
    }
    return base;
  }

  private static extractReplace(expr: string): ReplaceSpec | null {
    const parts: string[] = expr.split('##');
    if (parts.length < 2) {
      return null;
    }
    const first: number = expr.indexOf('##');
    const base: string = expr.substring(0, first);
    const rest: string = expr.substring(first + 2);
    const once: boolean = rest.endsWith('###');
    const cleaned: string = once ? rest.substring(0, rest.length - 3) : rest;
    const idx: number = cleaned.indexOf('##');
    const pattern: string = idx >= 0 ? cleaned.substring(0, idx) : cleaned;
    const replacement: string = idx >= 0 ? cleaned.substring(idx + 2) : '';
    if (pattern.length === 0) {
      return null;
    }
    const spec: ReplaceSpec = {
      base: base,
      pattern: pattern,
      replacement: replacement,
      once: once
    };
    return spec;
  }

  private static applyReplace(items: RuleItem[], spec: ReplaceSpec, vars: RuleVars): RuleItem[] {
    let regex: RegExp;
    try {
      regex = new RegExp(spec.pattern, spec.once ? '' : 'g');
    } catch (err) {
      hilog.warn(0x0000, TAG, 'invalid replace regex');
      return items;
    }
    const out: RuleItem[] = [];
    for (let i: number = 0; i < items.length; i++) {
      const item: RuleItem = items[i];
      const replaced: string = LegadoRule.fillTemplate(item.text, vars).replace(regex, spec.replacement);
      out.push({
        text: replaced,
        json: item.json,
        groups: item.groups,
        node: item.node
      });
    }
    return out;
  }

  private static evalBase(expr: string, input: RuleInput, vars: RuleVars, isList: boolean): RuleItem[] {
    let rule: string = expr.trim();
    if (rule.startsWith('@@')) {
      rule = rule.substring(2);
    }
    const getMatch: RegExpExecArray | null = /^@get:\{([^{}]+)\}$/.exec(rule);
    if (getMatch !== null) {
      const value: string = vars.values[getMatch[1].trim()] ?? '';
      return value.length > 0 ? [LegadoRule.textItem(value)] : [];
    }
    if (rule.startsWith('{{') && rule.endsWith('}}') && rule.indexOf('##') < 0) {
      const value: string = LegadoRule.fillTemplate(rule, vars);
      return value.length > 0 ? [LegadoRule.textItem(value)] : [];
    }
    if (rule.indexOf('{{') >= 0 && !LegadoRule.hasRulePrefix(rule)) {
      const value: string = LegadoRule.fillTemplate(rule, vars);
      return value.length > 0 ? [LegadoRule.textItem(value)] : [];
    }
    // 阅读 2.0 遗留的 {$.field} 单花括号模板，常见于 JSON 接口类书源的 bookUrl
    if (input.item !== null && input.item.json !== null &&
      rule.indexOf('{') >= 0 && rule.indexOf('{{') < 0) {
      const value: string = LegadoRule.fillObjectTemplate(rule, input.item, vars);
      return value.length > 0 ? [LegadoRule.textItem(value)] : [];
    }
    if (input.item !== null && /^\$\d+$/.test(rule) && input.item.groups.length > 0) {
      const idx: number = parseInt(rule.substring(1), 10);
      const value: string = idx < input.item.groups.length ? input.item.groups[idx] : '';
      return value.length > 0 ? [LegadoRule.textItem(value)] : [];
    }
    if (rule.startsWith(':')) {
      return LegadoRule.evalRegex(rule.substring(1), input, isList);
    }
    if (rule.startsWith('@xpath:') || rule.startsWith('@XPath:') || rule.startsWith('/')) {
      const xpath: string = rule.startsWith('/') ? rule : rule.substring(7);
      return LegadoRule.evalXPath(xpath, input);
    }
    if (rule.startsWith('@json:') || rule.startsWith('@Json:') ||
      rule.startsWith('$.') || rule.startsWith('$[') || rule.startsWith('$..')) {
      const path: string = rule.startsWith('@json:') || rule.startsWith('@Json:') ? rule.substring(6) : rule;
      return LegadoRule.evalJsonPath(path, input);
    }
    if (input.item !== null && input.item.json !== null) {
      return LegadoRule.evalJsonPath(rule, RuleInput.of('', null), input.item);
    }
    if (input.isJson() && LegadoRule.looksLikeJsonPath(rule)) {
      return LegadoRule.evalJsonPath(rule, input);
    }
    return LegadoRule.evalCss(rule, input);
  }

  private static hasRulePrefix(rule: string): boolean {
    return rule.startsWith('@css:') || rule.startsWith('@@') ||
      rule.startsWith('@xpath:') || rule.startsWith('@XPath:') ||
      rule.startsWith('@json:') || rule.startsWith('@Json:') || rule.startsWith('$') ||
      rule.startsWith('/') || rule.startsWith(':');
  }

  /** 把 {$.field} / {@get:var} 这类单花括号模板按当前 JSON 项求值 */
  private static fillObjectTemplate(raw: string, item: RuleItem, vars: RuleVars): string {
    return raw.replace(/\{([^{}]+)\}/g, (match: string, name: string): string => {
      const key: string = name.trim();
      const found: string[] = LegadoRule.evalField(key, RuleInput.of('', item), vars);
      return found.length > 0 ? found[0] : (vars.values[key] ?? '');
    });
  }

  private static looksLikeJsonPath(rule: string): boolean {
    return /^[a-zA-Z_$][\w$.[\]*'-]*$/.test(rule) || rule.startsWith('$');
  }

  private static textItem(text: string): RuleItem {
    const item: RuleItem = { text: text, json: null, groups: [], node: null };
    return item;
  }

  private static evalRegex(pattern: string, input: RuleInput, isList: boolean): RuleItem[] {
    let regex: RegExp;
    try {
      regex = new RegExp(pattern, isList ? 'g' : '');
    } catch (err) {
      hilog.warn(0x0000, TAG, 'invalid AllInOne regex');
      return [];
    }
    const source: string = input.item !== null ? input.item.text : input.content;
    const out: RuleItem[] = [];
    if (isList) {
      let match: RegExpExecArray | null = regex.exec(source);
      while (match !== null) {
        const groups: string[] = [];
        for (let i: number = 0; i < match.length; i++) {
          groups.push(match[i] ?? '');
        }
        out.push({
          text: groups.length > 1 ? groups[1] : match[0],
          json: null,
          groups: groups,
          node: null
        });
        if (match[0].length === 0) {
          break;
        }
        match = regex.exec(source);
      }
    } else {
      const match: RegExpExecArray | null = regex.exec(source);
      if (match !== null) {
        const groups: string[] = [];
        for (let i: number = 0; i < match.length; i++) {
          groups.push(match[i] ?? '');
        }
        out.push({
          text: groups.length > 1 ? groups[1] : match[0],
          json: null,
          groups: groups,
          node: null
        });
      }
    }
    return out;
  }

  private static evalXPath(xpath: string, input: RuleInput): RuleItem[] {
    const root: DomNode = input.item !== null && input.item.node !== null ? input.item.node : input.getDom();
    const result: XPathResult = LegadoDom.evalXPathResult(root, xpath);
    const values: string[] = LegadoDom.xpathValues(result);
    const out: RuleItem[] = [];
    for (let i: number = 0; i < values.length; i++) {
      if (values[i].trim().length === 0) {
        continue;
      }
      // 保留命中的 DOM 节点，字段规则才能继续在该元素上下文里求值
      const item: RuleItem = { text: values[i], json: null, groups: [], node: result.nodes[i] };
      out.push(item);
    }
    return out;
  }

  private static evalJsonPath(path: string, input: RuleInput, item: RuleItem | null = null): RuleItem[] {
    let root: Object | null = null;
    if (item !== null && item.json !== null) {
      root = item.json;
    } else if (input.item !== null && input.item.json !== null) {
      root = input.item.json;
    } else if (input.isJson()) {
      root = input.json;
    }
    if (root === null) {
      return [];
    }
    const values: Object[] = LegadoRule.jsonPath(root, path);
    const out: RuleItem[] = [];
    for (let i: number = 0; i < values.length; i++) {
      const value: Object = values[i];
      if (value === null || value === undefined) {
        continue;
      }
      if (typeof value === 'object') {
        out.push({
          text: JSON.stringify(value),
          json: value,
          groups: [],
          node: null
        });
      } else {
        out.push(LegadoRule.textItem(String(value)));
      }
    }
    return out;
  }

  static jsonPath(root: Object, path: string): Object[] {
    let clean: string = path.trim();
    if (clean.startsWith('@json:') || clean.startsWith('@Json:')) {
      clean = clean.substring(6);
    }
    if (clean.startsWith('$')) {
      clean = clean.substring(1);
    }
    if (clean.length === 0) {
      return [root];
    }
    if (clean.charAt(0) !== '.' && clean.charAt(0) !== '[') {
      clean = '.' + clean;
    }
    let current: Object[] = [root];
    const regex: RegExp = /\.\.([^.[\]]+)|\[\?\(@\.([\w-]+)\s*([!=]=)\s*['"]([^'"]*)['"]\)\]|\[([^\]]+)\]|\.([^.[\]]+)/g;
    let match: RegExpExecArray | null = regex.exec(clean);
    while (match !== null) {
      const next: Object[] = [];
      if (match[1] !== undefined) {
        for (let i: number = 0; i < current.length; i++) {
          LegadoRule.collectKey(current[i], match[1], next);
        }
      } else if (match[2] !== undefined) {
        const key: string = match[2];
        const op: string = match[3];
        const expected: string = match[4];
        for (let i: number = 0; i < current.length; i++) {
          if (current[i] instanceof Array) {
            const arr: Object[] = current[i] as Object[];
            for (let j: number = 0; j < arr.length; j++) {
              const rec: Record<string, Object> = arr[j] as Record<string, Object>;
              const actual: string = rec[key] === undefined || rec[key] === null ? '' : String(rec[key]);
              if ((op === '==' && actual === expected) || (op === '!=' && actual !== expected)) {
                next.push(arr[j]);
              }
            }
          }
        }
      } else if (match[5] !== undefined) {
        const selector: string = match[5].trim();
        for (let i: number = 0; i < current.length; i++) {
          LegadoRule.applyIndex(current[i], selector, next);
        }
      } else if (match[6] !== undefined) {
        const key: string = match[6];
        for (let i: number = 0; i < current.length; i++) {
          if (current[i] !== null && typeof current[i] === 'object' && !(current[i] instanceof Array)) {
            const value: Object | undefined = (current[i] as Record<string, Object>)[key];
            if (value !== undefined && value !== null) {
              next.push(value);
            }
          }
        }
      }
      current = next;
      match = regex.exec(clean);
    }
    const out: Object[] = [];
    for (let i: number = 0; i < current.length; i++) {
      if (current[i] instanceof Array) {
        const arr: Object[] = current[i] as Object[];
        for (let j: number = 0; j < arr.length; j++) {
          out.push(arr[j]);
        }
      } else {
        out.push(current[i]);
      }
    }
    return out;
  }

  private static collectKey(root: Object, key: string, out: Object[]): void {
    if (root === null || typeof root !== 'object') {
      return;
    }
    if (root instanceof Array) {
      const arr: Object[] = root as Object[];
      for (let i: number = 0; i < arr.length; i++) {
        LegadoRule.collectKey(arr[i], key, out);
      }
      return;
    }
    const rec: Record<string, Object> = root as Record<string, Object>;
    const keys: string[] = Object.keys(rec);
    for (let i: number = 0; i < keys.length; i++) {
      if (keys[i] === key && rec[keys[i]] !== undefined && rec[keys[i]] !== null) {
        out.push(rec[keys[i]]);
      } else if (typeof rec[keys[i]] === 'object') {
        LegadoRule.collectKey(rec[keys[i]], key, out);
      }
    }
  }

  private static applyIndex(root: Object, selector: string, out: Object[]): void {
    if (!(root instanceof Array)) {
      return;
    }
    const arr: Object[] = root as Object[];
    if (selector === '*') {
      for (let i: number = 0; i < arr.length; i++) {
        out.push(arr[i]);
      }
      return;
    }
    const parts: string[] = selector.split(',');
    for (let p: number = 0; p < parts.length; p++) {
      const part: string = parts[p].trim();
      const range: RegExpExecArray | null = /^(-?\d*):(-?\d*)(?::(-?\d+))?$/.exec(part);
      if (range !== null) {
        const start: number = range[1].length > 0 ? parseInt(range[1], 10) : 0;
        const end: number = range[2].length > 0
          ? (parseInt(range[2], 10) < 0 ? arr.length + parseInt(range[2], 10) : parseInt(range[2], 10))
          : arr.length - 1;
        const step: number = range[3] !== undefined ? parseInt(range[3], 10) : 1;
        for (let i: number = start; step > 0 ? i <= end : i >= end; i += step) {
          if (i >= 0 && i < arr.length) {
            out.push(arr[i]);
          }
        }
      } else {
        const idx: number = Number(part);
        if (!isNaN(idx)) {
          const real: number = idx < 0 ? arr.length + idx : idx;
          if (real >= 0 && real < arr.length) {
            out.push(arr[real]);
          }
        }
      }
    }
  }

  private static evalCss(rule: string, input: RuleInput): RuleItem[] {
    let expr: string = rule.trim();
    if (expr.startsWith('@css:')) {
      expr = expr.substring(5);
    }
    if (expr.startsWith('@@')) {
      expr = expr.substring(2);
    }
    const segments: string[] = expr.split('@');
    const root: DomNode = input.item !== null && input.item.node !== null ? input.item.node : input.getDom();
    // 单个终端（text / href / html / textNodes / 属性名）：对当前上下文节点直接取值
    if (segments.length === 1 && LegadoRule.isTerminal(segments[0].trim())) {
      const term: string = segments[0].trim().toLowerCase();
      let value: string = LegadoDom.cssValue(root, term);
      if (value.trim().length === 0 && BARE_ATTRS.indexOf(term) >= 0) {
        // 部分书源把 href / src 写在父节点上，向下找第一个有效属性作为兜底
        const desc: DomNode[] = LegadoDom.descendants(root);
        for (let d: number = 0; d < desc.length; d++) {
          const found: string = desc[d].attr(term);
          if (found.length > 0) {
            value = found;
            break;
          }
        }
      }
      return value.trim().length > 0 ? [LegadoRule.textItem(value)] : [];
    }
    let terminal: string = '';
    let indexSpec: string = '';
    while (segments.length > 1) {
      const last: string = segments[segments.length - 1].trim();
      if (LegadoRule.isIndexSpec(last)) {
        indexSpec = last;
        segments.pop();
        continue;
      }
      if (LegadoRule.isTerminal(last)) {
        terminal = last;
        segments.pop();
        continue;
      }
      break;
    }
    for (let i: number = 0; i < segments.length; i++) {
      const seg: string = segments[i].trim();
      segments[i] = seg.startsWith('@@') ? seg.substring(2) : seg;
    }
    if (indexSpec.length === 0 && segments.length > 1) {
      const tail: string = segments[segments.length - 1];
      if (!LegadoRule.looksLikeDefault(tail)) {
        const tailIdx: RegExpExecArray | null = /(!-?\d+|\.\d+)$/.exec(tail);
        if (tailIdx !== null) {
          indexSpec = tailIdx[1].startsWith('.') ? tailIdx[1].substring(1) : tailIdx[1];
          segments[segments.length - 1] = tail.substring(0, tail.length - tailIdx[0].length);
        }
      }
    }
    let nodes: DomNode[] = [];
    for (let i: number = 0; i < segments.length; i++) {
      const seg: string = segments[i].trim();
      const selector: string = LegadoRule.looksLikeDefault(seg) ? seg : LegadoRule.stripIndexSuffix(seg);
      if (i === 0) {
        nodes = LegadoRule.queryFirst(root, selector);
      } else {
        const next: DomNode[] = [];
        for (let n: number = 0; n < nodes.length; n++) {
          const found: DomNode[] = LegadoRule.queryChild(nodes[n], selector);
          for (let f: number = 0; f < found.length; f++) {
            if (next.indexOf(found[f]) < 0) {
              next.push(found[f]);
            }
          }
        }
        nodes = next;
      }
    }
    const attr: string = terminal.length > 0 ? terminal : 'outerhtml';
    let values: string[] = [];
    if (attr === 'all') {
      const merged: string[] = [];
      for (let i: number = 0; i < nodes.length; i++) {
        merged.push(nodes[i].outerHtml());
      }
      values = [merged.join('')];
    } else {
      for (let i: number = 0; i < nodes.length; i++) {
        const value: string = LegadoDom.cssValue(nodes[i], attr);
        if (value.trim().length > 0) {
          values.push(value);
        }
      }
    }
    values = LegadoRule.applyIndexSpec(values, indexSpec);
    const out: RuleItem[] = [];
    for (let i: number = 0; i < values.length; i++) {
      const node: DomNode | null = nodes.length === values.length ? nodes[i] : null;
      const item: RuleItem = { text: values[i], json: null, groups: [], node: node };
      out.push(item);
    }
    return out;
  }

  /** 判断一段是否 Legado JSOUP 默认规则 */
  private static looksLikeDefault(selector: string): boolean {
    return /^(class|tag|id|text|children)\./.test(selector) || selector === 'children';
  }

  private static queryFirst(root: DomNode, selector: string): DomNode[] {
    if (LegadoRule.looksLikeDefault(selector)) {
      return LegadoDom.queryDefault(root, selector);
    }
    return LegadoRule.queryCssWithSelf(root, selector);
  }

  private static queryChild(node: DomNode, selector: string): DomNode[] {
    if (LegadoRule.looksLikeDefault(selector)) {
      return LegadoDom.queryDefault(node, selector);
    }
    return LegadoDom.queryCss(node, selector);
  }

  private static queryCssWithSelf(root: DomNode, selector: string): DomNode[] {
    const clean: string = LegadoRule.stripIndexSuffix(selector);
    if (clean === '*') {
      const out: DomNode[] = [];
      if (root.tag !== '#root') {
        out.push(root);
      }
      const desc: DomNode[] = LegadoDom.descendants(root);
      for (let i: number = 0; i < desc.length; i++) {
        out.push(desc[i]);
      }
      return out;
    }
    const out: DomNode[] = LegadoDom.queryCss(root, clean);
    if (root.tag !== '#root' && LegadoRule.matchSingle(root, clean)) {
      out.unshift(root);
    }
    return out;
  }

  private static matchSingle(node: DomNode, selector: string): boolean {
    const scope: DomNode = node.parent !== null ? node.parent : node;
    const found: DomNode[] = LegadoDom.queryCss(scope, selector);
    return found.indexOf(node) >= 0;
  }

  private static stripIndexSuffix(selector: string): string {
    let out: string = selector.replace(/!-?\d+$/, '').replace(/\.\d+$/, '');
    if (out.length === 0) {
      out = '*';
    }
    return out;
  }

  private static isIndexSpec(token: string): boolean {
    return /^-?\d+$/.test(token) || /^!-?\d+$/.test(token) || /^\[[\d,:\-]+\]$/.test(token);
  }

  private static isTerminal(token: string): boolean {
    const lower: string = token.toLowerCase();
    if (LegadoRule.looksLikeDefault(lower) || lower === 'children') {
      return false;
    }
    if (TERMINAL_SET.indexOf(lower) >= 0) {
      return true;
    }
    if (HTML_TAGS.indexOf(lower) >= 0) {
      return false;
    }
    return /^[a-z][\w-]*$/.test(lower);
  }

  private static isBareAttr(token: string): boolean {
    const lower: string = token.toLowerCase();
    return BARE_ATTRS.indexOf(lower) >= 0;
  }

  private static applyIndexSpec(values: string[], spec: string): string[] {
    if (spec.length === 0) {
      return values;
    }
    const out: string[] = [];
    if (spec.startsWith('!')) {
      const exclude: number = parseInt(spec.substring(1), 10);
      for (let i: number = 0; i < values.length; i++) {
        if (i !== exclude) {
          out.push(values[i]);
        }
      }
      return out;
    }
    if (spec.startsWith('[') && spec.endsWith(']')) {
      const parts: string[] = spec.substring(1, spec.length - 1).split(',');
      for (let i: number = 0; i < parts.length; i++) {
        const idx: number = Number(parts[i].trim());
        if (!isNaN(idx)) {
          const real: number = idx < 0 ? values.length + idx : idx;
          if (real >= 0 && real < values.length) {
            out.push(values[real]);
          }
        }
      }
      return out;
    }
    const idx: number = Number(spec);
    if (!isNaN(idx)) {
      const real: number = idx < 0 ? values.length + idx : idx;
      if (real >= 0 && real < values.length) {
        out.push(values[real]);
      }
    }
    return out;
  }
}

const TERMINAL_SET: string[] = ['text', 'html', 'outerhtml', 'all', 'owntext', 'textnodes'];
const BARE_ATTRS: string[] = ['href', 'src', 'data-src', 'data-original', 'alt', 'title', 'content', 'value'];
const HTML_TAGS: string[] = [
  'a', 'abbr', 'article', 'aside', 'b', 'blockquote', 'body', 'br', 'button', 'caption',
  'code', 'dd', 'div', 'dl', 'dt', 'em', 'footer', 'form', 'h1', 'h2', 'h3', 'h4', 'h5',
  'h6', 'head', 'header', 'hr', 'html', 'i', 'img', 'input', 'label', 'li', 'main', 'nav',
  'ol', 'option', 'p', 'pre', 'section', 'select', 'small', 'span', 'strong', 'sub', 'sup',
  'table', 'tbody', 'td', 'textarea', 'tfoot', 'th', 'thead', 'tr', 'u', 'ul'
];

/**
 * {{}} 内的受限表达式求值器：变量、数字、字符串、括号、算术、比较、三元与少量纯函数。
 * ArkTS 不允许动态执行脚本，这里只解析书源模板里高频出现的表达式形式。
 */
class ExprParser {
  private text: string;
  private pos: number = 0;
  private vars: RuleVars;

  constructor(text: string, vars: RuleVars) {
    this.text = text;
    this.vars = vars;
  }

  evaluate(): string {
    try {
      const value: string | number | boolean = this.parseTernary();
      return String(value);
    } catch (err) {
      return '';
    }
  }

  private skip(): void {
    while (this.pos < this.text.length && /\s/.test(this.text.charAt(this.pos))) {
      this.pos++;
    }
  }

  private peek(token: string): boolean {
    this.skip();
    return this.text.startsWith(token, this.pos);
  }

  private take(token: string): boolean {
    if (this.peek(token)) {
      this.pos += token.length;
      return true;
    }
    return false;
  }

  /** 括号内表达式的终止边界，避免内层解析越过右括号 */
  private atStop(): boolean {
    this.skip();
    if (this.pos >= this.text.length) {
      return true;
    }
    const ch: string = this.text.charAt(this.pos);
    return ch === ')' || ch === ':' || ch === ',';
  }

  private parseTernary(): string | number | boolean {
    const cond: string | number | boolean = this.parseCompare();
    if (this.take('?')) {
      const yes: string | number | boolean = this.parseTernary();
      this.take(':');
      const no: string | number | boolean = this.parseTernary();
      return ExprParser.truthy(cond) ? yes : no;
    }
    return cond;
  }

  private parseCompare(): string | number | boolean {
    const left: string | number | boolean = this.parseAdd();
    const ops: string[] = ['==', '!=', '>=', '<=', '>', '<'];
    for (let i: number = 0; i < ops.length; i++) {
      if (this.atStop()) {
        break;
      }
      if (this.take(ops[i])) {
        return ExprParser.compare(left, this.parseAdd(), ops[i]);
      }
    }
    return left;
  }

  private parseAdd(): string | number | boolean {
    let left: string | number | boolean = this.parseMul();
    while (this.pos < this.text.length && !this.atStop()) {
      if (this.take('+')) {
        left = ExprParser.add(left, this.parseMul());
      } else if (this.take('-')) {
        left = ExprParser.num(left) - ExprParser.num(this.parseMul());
      } else {
        break;
      }
    }
    return left;
  }

  private parseMul(): string | number | boolean {
    let left: string | number | boolean = this.parseUnary();
    while (this.pos < this.text.length && !this.atStop()) {
      if (this.take('*')) {
        left = ExprParser.num(left) * ExprParser.num(this.parseUnary());
      } else if (this.take('/')) {
        const right: number = ExprParser.num(this.parseUnary());
        left = right === 0 ? 0 : ExprParser.num(left) / right;
      } else if (this.take('%')) {
        const right: number = ExprParser.num(this.parseUnary());
        left = right === 0 ? 0 : ExprParser.num(left) % right;
      } else {
        break;
      }
    }
    return left;
  }

  private parseUnary(): string | number | boolean {
    if (this.take('-')) {
      return -ExprParser.num(this.parseUnary());
    }
    if (this.take('+')) {
      return ExprParser.num(this.parseUnary());
    }
    if (this.take('!')) {
      return !ExprParser.truthy(this.parseUnary());
    }
    return this.parseAtom();
  }

  private parseAtom(): string | number | boolean {
    this.skip();
    if (this.take('(')) {
      const value: string | number | boolean = this.parseTernary();
      this.take(')');
      return value;
    }
    const ch: string = this.text.charAt(this.pos);
    if (ch === '"' || ch === "'") {
      this.pos++;
      let buf: string = '';
      while (this.pos < this.text.length && this.text.charAt(this.pos) !== ch) {
        if (this.text.charAt(this.pos) === '\\' && this.pos + 1 < this.text.length) {
          this.pos++;
        }
        buf += this.text.charAt(this.pos);
        this.pos++;
      }
      this.pos++;
      return buf;
    }
    const ident: RegExpExecArray | null = /^[A-Za-z_$][\w$.]*/.exec(this.text.substring(this.pos));
    if (ident !== null) {
      this.pos += ident[0].length;
      const name: string = ident[0];
      if (this.take('(')) {
        const args: (string | number | boolean)[] = [];
        if (!this.peek(')')) {
          args.push(this.parseTernary());
          while (this.take(',')) {
            args.push(this.parseTernary());
          }
        }
        this.take(')');
        return ExprParser.call(name, args);
      }
      const stored: string | undefined = this.vars.values[name];
      return stored === undefined ? '' : stored;
    }
    const num: RegExpExecArray | null = /^\d+(?:\.\d+)?/.exec(this.text.substring(this.pos));
    if (num !== null) {
      this.pos += num[0].length;
      return Number(num[0]);
    }
    this.pos++;
    return '';
  }

  private static num(value: string | number | boolean): number {
    if (typeof value === 'number') {
      return value;
    }
    if (typeof value === 'boolean') {
      return value ? 1 : 0;
    }
    if (value.trim().length === 0) {
      return 0;
    }
    const n: number = Number(value);
    return isNaN(n) ? 0 : n;
  }

  private static add(a: string | number | boolean, b: string | number | boolean): string | number {
    const sa: string = String(a);
    const sb: string = String(b);
    // 变量在 Legado 里都是字符串，但书源作者写 {{page+1}} 时期望算术，数字型一律做加法
    if (sa.trim().length > 0 && sb.trim().length > 0 && !isNaN(Number(sa)) && !isNaN(Number(sb))) {
      return Number(sa) + Number(sb);
    }
    return sa + sb;
  }

  private static compare(a: string | number | boolean, b: string | number | boolean, op: string): boolean {
    if (op === '==' || op === '!=') {
      const sameText: boolean = String(a) === String(b);
      const na: number = ExprParser.num(a);
      const nb: number = ExprParser.num(b);
      const sameNum: boolean = !isNaN(na) && !isNaN(nb) && na === nb;
      const eq: boolean = sameText || (sameNum && String(a).trim().length > 0 && String(b).trim().length > 0);
      return op === '==' ? eq : !eq;
    }
    const x: number = ExprParser.num(a);
    const y: number = ExprParser.num(b);
    if (op === '>') {
      return x > y;
    }
    if (op === '<') {
      return x < y;
    }
    if (op === '>=') {
      return x >= y;
    }
    return x <= y;
  }

  private static truthy(value: string | number | boolean): boolean {
    if (typeof value === 'boolean') {
      return value;
    }
    if (typeof value === 'number') {
      return value !== 0;
    }
    return value.length > 0 && value !== '0' && value !== 'false' && value !== 'null';
  }

  private static call(name: string, args: (string | number | boolean)[]): string {
    const arg: string = args.length > 0 ? String(args[0]) : '';
    if (name === 'encodeURIComponent') {
      return encodeURIComponent(arg);
    }
    if (name === 'decodeURIComponent') {
      try {
        return decodeURIComponent(arg);
      } catch (err) {
        return arg;
      }
    }
    if (name === 'String' || name === 'str') {
      return arg;
    }
    if (name === 'Number' || name === 'parseInt') {
      const n: number = Number(arg);
      return isNaN(n) ? '0' : String(n);
    }
    if (name === 'JSON.stringify') {
      return args.length > 0 ? JSON.stringify(args[0]) : '';
    }
    if (name === 'java.base64Encode') {
      try {
        const bytes: Uint8Array = new util.TextEncoder().encodeInto(arg);
        return new util.Base64Helper().encodeToStringSync(bytes);
      } catch (err) {
        return '';
      }
    }
    if (name === 'java.log' || name === 'java.timeFormat') {
      return '';
    }
    return '';
  }
}
