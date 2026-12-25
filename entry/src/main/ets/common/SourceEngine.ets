import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  BookSource, ChapterItem, ExploreCategory, LegadoRuleSearch, SearchResult, SourceCheckResult
} from '../model/Book';
import { LegadoDom } from './LegadoDom';
import { GuangyuAdapter } from './GuangyuAdapter';
import { LegadoRule, RuleInput, RuleItem, RuleVars, UrlRequest } from './LegadoRule';

const TAG: string = 'ShiyueSource';

interface Fetched {
  text: string;
  url: string;
}

interface JsCandidate {
  name: string;
  rule: string | undefined;
}

export class SourceEngine {
  static async request(
    url: string,
    body: string = '',
    headers: Record<string, string> = {},
    charset: string = '',
    timeoutMs: number = 20000
  ): Promise<string> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const header: Record<string, string> = {
        'User-Agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36',
        'Accept': 'text/html,application/json,*/*;q=0.8'
      };
      const keys: string[] = Object.keys(headers);
      for (let i: number = 0; i < keys.length; i++) {
        header[keys[i]] = headers[keys[i]];
      }
      const options: http.HttpRequestOptions = {
        method: body.length > 0 ? http.RequestMethod.POST : http.RequestMethod.GET,
        header: header,
        extraData: body.length > 0 ? body : undefined,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: timeoutMs,
        readTimeout: timeoutMs
      };
      const response: http.HttpResponse = await request.request(url, options);
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`HTTP ${response.responseCode}`);
      }
      return SourceEngine.decode(response, charset);
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : String(err);
      hilog.error(0x0000, TAG, 'request failed: %{public}s', msg);
      throw new Error(`网络请求失败: ${msg}`);
    } finally {
      request.destroy();
    }
  }

  private static decode(response: http.HttpResponse, charset: string): string {
    if (!(response.result instanceof ArrayBuffer)) {
      return response.result === undefined || response.result === null ? '' : String(response.result);
    }
    const bytes: Uint8Array = new Uint8Array(response.result as ArrayBuffer);
    let enc: string = charset.toLowerCase();
    if (enc.length === 0 || enc === 'escape') {
      const head: string = util.TextDecoder.create('utf-8')
        .decodeToString(bytes.subarray(0, Math.min(bytes.length, 2048)));
      const m: RegExpExecArray | null = /charset\s*=\s*["']?([\w-]+)/i.exec(head);
      enc = m !== null ? m[1].toLowerCase() : 'utf-8';
    }
    // 书源常写 gbk/gb2312，统一用超集 gb18030 解码，避免 TextDecoder 不支持别名
    if (enc === 'gbk' || enc === 'gb2312' || enc === 'gb_2312' || enc === 'gb-2312') {
      enc = 'gb18030';
    }
    try {
      return util.TextDecoder.create(enc).decodeToString(bytes);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'decode charset %{public}s failed, fallback utf-8', enc);
      return util.TextDecoder.create('utf-8').decodeToString(bytes);
    }
  }

  static resolveUrl(baseUrl: string, relative: string): string {
    if (relative.length === 0) {
      return '';
    }
    if (relative.startsWith('http://') || relative.startsWith('https://')) {
      return relative;
    }
    const optIdx: number = SourceEngine.findOptionComma(relative);
    const link: string = optIdx >= 0 ? relative.substring(0, optIdx) : relative;
    const option: string = optIdx >= 0 ? relative.substring(optIdx) : '';
    let resolved: string;
    if (link.startsWith('//')) {
      resolved = 'https:' + link;
    } else if (link.startsWith('/')) {
      const originMatch: RegExpExecArray | null = /^(https?:\/\/[^/]+)/.exec(baseUrl);
      resolved = originMatch !== null ? originMatch[1] + link : link;
    } else {
      const base: string = baseUrl.endsWith('/') ? baseUrl : `${baseUrl}/`;
      resolved = base + link;
    }
    return resolved + option;
  }

  private static findOptionComma(spec: string): number {
    let bracket: number = 0;
    let quote: string = '';
    for (let i: number = 0; i < spec.length; i++) {
      const ch: string = spec.charAt(i);
      if (quote.length > 0) {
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
      } else if (ch === ',' && bracket === 0 && spec.charAt(i + 1) === '{') {
        return i;
      }
    }
    return -1;
  }

  private static sourceHeaders(source: BookSource): Record<string, string> {
    const out: Record<string, string> = {};
    const raw: string = source.header ?? '';
    if (raw.trim().length === 0) {
      return out;
    }
    try {
      const obj: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      const keys: string[] = Object.keys(obj);
      for (let i: number = 0; i < keys.length; i++) {
        const val: Object = obj[keys[i]];
        if (val !== undefined && val !== null) {
          out[keys[i]] = String(val);
        }
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'invalid source header');
    }
    return out;
  }

  private static async fetchBySpec(
    rawUrl: string,
    source: BookSource,
    vars: RuleVars,
    timeoutMs: number = 20000
  ): Promise<Fetched> {
    const opt: UrlRequest = LegadoRule.parseUrl(rawUrl, vars);
    const url: string = SourceEngine.resolveUrl(source.bookSourceUrl ?? '', opt.url);
    const headers: Record<string, string> = SourceEngine.sourceHeaders(source);
    const reqKeys: string[] = Object.keys(opt.headers);
    for (let i: number = 0; i < reqKeys.length; i++) {
      headers[reqKeys[i]] = opt.headers[reqKeys[i]];
    }
    const text: string = await SourceEngine.request(url, opt.body, headers, opt.charset, timeoutMs);
    const fetched: Fetched = { text: text, url: url };
    return fetched;
  }

  private static first(values: string[]): string {
    for (let i: number = 0; i < values.length; i++) {
      if (values[i].trim().length > 0) {
        return values[i].trim();
      }
    }
    return '';
  }

  static async search(source: BookSource, keyword: string, timeoutMs: number = 20000): Promise<SearchResult[]> {
    if (GuangyuAdapter.isGuangyu(source)) {
      return GuangyuAdapter.search(source, keyword, timeoutMs);
    }
    const searchUrl: string = source.searchUrl ?? '';
    if (searchUrl.trim().length === 0 || source.ruleSearch === undefined) {
      return [];
    }
    const vars: RuleVars = LegadoRule.newVars();
    vars.values['key'] = keyword;
    vars.values['searchPage'] = '1';
    vars.values['page'] = '1';
    vars.values['baseUrl'] = source.bookSourceUrl ?? '';
    const fetched: Fetched = await SourceEngine.fetchBySpec(searchUrl, source, vars, timeoutMs);
    const listRule: string = source.ruleSearch.bookList ?? '';
    const items: RuleItem[] = LegadoRule.evalList(listRule, fetched.text, vars);
    const results: SearchResult[] = [];
    for (let i: number = 0; i < items.length; i++) {
      const itemInput: RuleInput = RuleInput.of('', items[i]);
      const title: string = SourceEngine.first(LegadoRule.evalField(source.ruleSearch.name, itemInput, vars));
      const author: string = SourceEngine.first(LegadoRule.evalField(source.ruleSearch.author, itemInput, vars));
      const bookUrl: string = SourceEngine.first(LegadoRule.evalField(source.ruleSearch.bookUrl, itemInput, vars));
      if (title.length === 0 || bookUrl.length === 0) {
        continue;
      }
      const coverRule: string = source.ruleSearch.coverUrl ?? '';
      const coverRaw: string = coverRule.trim().length > 0
        ? SourceEngine.first(LegadoRule.evalField(coverRule, itemInput, vars)).trim()
        : '';
      results.push({
        title: LegadoDom.stripTags(title).trim(),
        author: LegadoDom.stripTags(author).trim(),
        catalogUrl: SourceEngine.resolveUrl(fetched.url, bookUrl),
        sourceId: source.id,
        sourceName: source.bookSourceName,
        coverUrl: coverRaw.length > 0 ? SourceEngine.resolveUrl(fetched.url, coverRaw) : ''
      });
    }
    return results;
  }

  /**
   * 解析书源的发现页分类。Legado exploreUrl 为换行分隔的「标题::URL」，
   * 部分书源用 JSON 数组；光遇聚合等直连书源由适配器自行拉取分类。
   */
  static async exploreCategories(source: BookSource): Promise<ExploreCategory[]> {
    if (GuangyuAdapter.isGuangyu(source)) {
      return GuangyuAdapter.exploreCategories(source);
    }
    const raw: string = (source.exploreUrl ?? '').trim();
    if (raw.length === 0 || LegadoRule.hasJs(raw)) {
      return [];
    }
    const pairs: string[] = [];
    if (raw.startsWith('[')) {
      try {
        const arr: Object[] = JSON.parse(raw) as Object[];
        for (let i: number = 0; i < arr.length; i++) {
          const rec: Record<string, Object> = arr[i] as Record<string, Object>;
          const title: string = typeof rec['title'] === 'string' ? rec['title'] as string : '';
          const url: string = typeof rec['url'] === 'string' ? rec['url'] as string : '';
          pairs.push(`${title}::${url}`);
        }
      } catch (err) {
        return [];
      }
    } else {
      const lines: string[] = raw.split(/\r?\n/);
      for (let i: number = 0; i < lines.length; i++) {
        pairs.push(lines[i]);
      }
    }
    const out: ExploreCategory[] = [];
    for (let i: number = 0; i < pairs.length; i++) {
      const line: string = pairs[i].trim();
      if (line.length === 0 || line.startsWith('#')) {
        continue;
      }
      const idx: number = line.indexOf('::');
      if (idx <= 0) {
        continue;
      }
      const title: string = line.substring(0, idx).trim();
      const url: string = line.substring(idx + 2).trim();
      if (title.length === 0 || url.length === 0 || LegadoRule.hasJs(url)) {
        continue;
      }
      out.push({
        id: `${source.id}::${out.length}`,
        title: title,
        url: url,
        group: '',
        sourceId: source.id,
        sourceName: source.bookSourceName
      });
    }
    return out;
  }

  /** 加载发现分类书单：优先 ruleExplore，缺省回退 ruleSearch，分页变量 {{page}} 由规则引擎填充 */
  static async explore(
    source: BookSource,
    url: string,
    page: number = 1,
    timeoutMs: number = 20000
  ): Promise<SearchResult[]> {
    if (GuangyuAdapter.isGuangyu(source)) {
      return GuangyuAdapter.explore(source, url, page, timeoutMs);
    }
    const rules: LegadoRuleSearch = source.ruleExplore !== undefined &&
      (source.ruleExplore.bookList ?? '').trim().length > 0
      ? source.ruleExplore
      : source.ruleSearch;
    const listRule: string = rules.bookList ?? '';
    if (listRule.trim().length === 0 || LegadoRule.hasJs(listRule)) {
      return [];
    }
    const vars: RuleVars = LegadoRule.newVars();
    vars.values['page'] = `${page}`;
    vars.values['baseUrl'] = source.bookSourceUrl ?? '';
    const fetched: Fetched = await SourceEngine.fetchBySpec(url, source, vars, timeoutMs);
    const items: RuleItem[] = LegadoRule.evalList(listRule, fetched.text, vars);
    const results: SearchResult[] = [];
    for (let i: number = 0; i < items.length; i++) {
      const itemInput: RuleInput = RuleInput.of('', items[i]);
      const title: string = SourceEngine.first(LegadoRule.evalField(rules.name, itemInput, vars));
      const author: string = SourceEngine.first(LegadoRule.evalField(rules.author, itemInput, vars));
      const bookUrl: string = SourceEngine.first(LegadoRule.evalField(rules.bookUrl, itemInput, vars));
      if (title.length === 0 || bookUrl.length === 0) {
        continue;
      }
      const coverRule: string = rules.coverUrl ?? '';
      const coverRaw: string = coverRule.trim().length > 0
        ? SourceEngine.first(LegadoRule.evalField(coverRule, itemInput, vars)).trim()
        : '';
      results.push({
        title: LegadoDom.stripTags(title).trim(),
        author: LegadoDom.stripTags(author).trim(),
        catalogUrl: SourceEngine.resolveUrl(fetched.url, bookUrl),
        sourceId: source.id,
        sourceName: source.bookSourceName,
        coverUrl: coverRaw.length > 0 ? SourceEngine.resolveUrl(fetched.url, coverRaw) : ''
      });
    }
    return results;
  }

  static async fetchCatalog(
    source: BookSource,
    catalogUrl: string,
    timeoutMs: number = 20000
  ): Promise<ChapterItem[]> {
    if (GuangyuAdapter.isGuangyu(source)) {
      return GuangyuAdapter.fetchCatalog(source, catalogUrl, timeoutMs);
    }
    const vars: RuleVars = LegadoRule.newVars();
    vars.values['page'] = '1';
    vars.values['baseUrl'] = source.bookSourceUrl ?? '';
    let fetched: Fetched = await SourceEngine.fetchBySpec(catalogUrl, source, vars, timeoutMs);

    const tocUrlRule: string | undefined = source.ruleBookInfo.tocUrl;
    if (tocUrlRule !== undefined && tocUrlRule.trim().length > 0) {
      const tocValues: string[] = LegadoRule.evalField(tocUrlRule, RuleInput.of(fetched.text), vars);
      const tocUrl: string = SourceEngine.first(tocValues);
      if (tocUrl.length > 0) {
        fetched = await SourceEngine.fetchBySpec(
          SourceEngine.resolveUrl(fetched.url, tocUrl), source, vars, timeoutMs
        );
      }
    }
    if (source.ruleToc === undefined) {
      return [];
    }
    const items: RuleItem[] = LegadoRule.evalList(source.ruleToc.chapterList, fetched.text, vars);
    const chapters: ChapterItem[] = [];
    for (let i: number = 0; i < items.length; i++) {
      const itemInput: RuleInput = RuleInput.of('', items[i]);
      const name: string = SourceEngine.first(LegadoRule.evalField(source.ruleToc.chapterName, itemInput, vars));
      const url: string = SourceEngine.first(LegadoRule.evalField(source.ruleToc.chapterUrl, itemInput, vars));
      if (name.length === 0 || url.length === 0) {
        continue;
      }
      chapters.push({
        index: chapters.length,
        title: LegadoDom.stripTags(name).trim(),
        url: SourceEngine.resolveUrl(fetched.url, url)
      });
    }
    return chapters;
  }

  static async fetchContent(
    source: BookSource,
    chapterUrl: string,
    timeoutMs: number = 20000
  ): Promise<string> {
    if (GuangyuAdapter.isGuangyu(source)) {
      return GuangyuAdapter.fetchContent(source, chapterUrl, timeoutMs);
    }
    if (source.ruleContent === undefined) {
      return '';
    }
    const vars: RuleVars = LegadoRule.newVars();
    vars.values['page'] = '1';
    vars.values['baseUrl'] = source.bookSourceUrl ?? '';
    const fetched: Fetched = await SourceEngine.fetchBySpec(chapterUrl, source, vars, timeoutMs);
    const values: string[] = LegadoRule.evalField(
      source.ruleContent.content,
      RuleInput.of(fetched.text),
      vars
    );
    let content: string = values.join('\n\n');
    const sourceRegex: string = source.ruleContent.sourceRegex ?? '';
    if (sourceRegex.trim().length > 0) {
      try {
        const m: RegExpExecArray | null = new RegExp(sourceRegex).exec(fetched.text);
        if (m !== null) {
          content = m.length > 1 ? (m[1] ?? '') : m[0];
        }
      } catch (err) {
        hilog.warn(0x0000, TAG, 'invalid sourceRegex');
      }
    }
    content = LegadoDom.stripTags(content)
      .replace(/&nbsp;/gi, ' ')
      .replace(/[\u3000]+/g, ' ')
      .replace(/\n{3,}/g, '\n\n')
      .trim();
    const replaceRegex: string = source.ruleContent.replaceRegex ?? '';
    if (replaceRegex.trim().length > 0) {
      content = SourceEngine.applyReplaceRegex(content, replaceRegex);
    }
    return content;
  }

  /**
   * 书源连通性与规则校验：静态配置 → 搜索 → 目录 → 正文逐级验证，返回首个失败阶段。
   */
  static async validate(source: BookSource, keyword: string): Promise<SourceCheckResult> {
    if (GuangyuAdapter.isGuangyu(source)) {
      return GuangyuAdapter.validate(source, keyword);
    }
    const baseUrl: string = source.bookSourceUrl ?? '';
    if (!/^https?:\/\//i.test(baseUrl)) {
      return { ok: false, stage: 'config', detail: '书源地址无效（需以 http:// 或 https:// 开头）' };
    }
    if ((source.searchUrl ?? '').trim().length === 0) {
      return { ok: false, stage: 'config', detail: '缺少 searchUrl' };
    }

    // 逐字段列出含 JS 脚本的规则，让失败原因可定位（Legado 用 Rhino 执行，本端只支持声明式规则）
    const jsFields: string[] = [];
    const jsCandidates: JsCandidate[] = [
      { name: 'searchUrl', rule: source.searchUrl }, { name: 'header', rule: source.header },
      { name: 'jsLib', rule: source.jsLib }, { name: 'loginUrl', rule: source.loginUrl },
      { name: 'exploreUrl', rule: source.exploreUrl },
      { name: 'ruleSearch.bookList', rule: source.ruleSearch?.bookList },
      { name: 'ruleSearch.name', rule: source.ruleSearch?.name },
      { name: 'ruleSearch.author', rule: source.ruleSearch?.author },
      { name: 'ruleSearch.bookUrl', rule: source.ruleSearch?.bookUrl },
      { name: 'ruleBookInfo.tocUrl', rule: source.ruleBookInfo?.tocUrl },
      { name: 'ruleToc.chapterList', rule: source.ruleToc?.chapterList },
      { name: 'ruleToc.chapterName', rule: source.ruleToc?.chapterName },
      { name: 'ruleToc.chapterUrl', rule: source.ruleToc?.chapterUrl },
      { name: 'ruleContent.content', rule: source.ruleContent?.content },
      { name: 'ruleContent.nextContentUrl', rule: source.ruleContent?.nextContentUrl },
      { name: 'ruleContent.webJs', rule: source.ruleContent?.webJs }
    ];
    for (let i: number = 0; i < jsCandidates.length; i++) {
      const name: string = jsCandidates[i].name;
      const rule: string | undefined = jsCandidates[i].rule;
      if (LegadoRule.hasJs(rule) || (name === 'jsLib' && (rule ?? '').trim().length > 0) ||
        (name === 'ruleContent.webJs' && (rule ?? '').trim().length > 0)) {
        jsFields.push(name);
      }
    }
    const jsHint: string = jsFields.length > 0
      ? `；含 JS 规则（${jsFields.slice(0, 3).join('、')}${jsFields.length > 3 ? ' 等' : ''}），本端不执行脚本`
      : '';

    // 静态检查只保留必要项，其余交给实测，避免把合法书源提前判死
    if ((source.ruleSearch?.bookList ?? '').trim().length === 0) {
      return { ok: false, stage: 'config', detail: `ruleSearch 缺少 bookList${jsHint}` };
    }

    const checkTimeoutMs: number = 8000;
    let stage: string = 'search';
    try {
      const found: SearchResult[] = await SourceEngine.search(source, keyword, checkTimeoutMs);
      if (found.length === 0) {
        return { ok: false, stage: 'search', detail: `搜索无结果（关键词「${keyword}」或搜索规则不匹配）${jsHint}` };
      }
      stage = 'catalog';
      const chapters: ChapterItem[] = await SourceEngine.fetchCatalog(source, found[0].catalogUrl, checkTimeoutMs);
      if (chapters.length === 0) {
        return { ok: false, stage: 'catalog', detail: `《${found[0].title}》目录为空（目录规则不匹配）${jsHint}` };
      }
      stage = 'content';
      const content: string = await SourceEngine.fetchContent(source, chapters[0].url, checkTimeoutMs);
      if (content.length === 0) {
        return { ok: false, stage: 'content', detail: `《${found[0].title}》正文为空（正文规则不匹配）${jsHint}` };
      }
      const detail: string = `校验通过：搜索 ${found.length} 条，目录 ${chapters.length} 章，` +
        `正文 ${content.length} 字${jsHint}`;
      return { ok: true, stage: 'done', detail: detail };
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : String(err);
      const label: string = stage === 'search' ? '搜索失败' : (stage === 'catalog' ? '目录失败' : '正文失败');
      return { ok: false, stage: stage, detail: `${label}：${msg}${jsHint}` };
    }
  }

  private static applyReplaceRegex(content: string, rule: string): string {
    let expr: string = rule.trim();
    if (expr.startsWith('##')) {
      expr = expr.substring(2);
    }
    const idx: number = expr.indexOf('##');
    const pattern: string = idx >= 0 ? expr.substring(0, idx) : expr;
    const replacement: string = idx >= 0 ? expr.substring(idx + 2) : '';
    if (pattern.length === 0) {
      return content;
    }
    try {
      return content.replace(new RegExp(pattern, 'g'), replacement);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'invalid replaceRegex');
      return content;
    }
  }
}
