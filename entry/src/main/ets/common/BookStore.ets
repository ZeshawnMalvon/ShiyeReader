import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { util } from '@kit.ArkTS';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { bookParser } from '@kit.ReaderKit';
import {
  BookItem, BookSource, BookSourceType, ChapterItem, COVER_COLORS,
  LegadoRuleBookInfo, LegadoRuleContent, LegadoRuleExplore, LegadoRuleSearch, LegadoRuleToc,
  ReaderSettings, SourceImportResult, createBookId, defaultReaderSettings, emptyProgress, withCheckState
} from '../model/Book';
import { LegadoRule } from './LegadoRule';

const TAG: string = 'ShiyueStore';
const STORE_NAME: string = 'shiyue_store';
const KEY_BOOKS: string = 'books';
const KEY_SOURCES: string = 'sources';
const KEY_SETTINGS: string = 'settings';
const SUPPORTED_EXT: string[] = ['txt', 'epub', 'mobi', 'azw', 'azw3'];

interface DecodedTxt {
  text: string;
  needRewrite: boolean;
}

export class BookStore {
  private static context: common.UIAbilityContext | null = null;
  private static store: preferences.Preferences | null = null;
  private static initPromise: Promise<void> | null = null;
  private static checkedTxtKeys: Set<string> = new Set<string>();

  static init(context: common.UIAbilityContext): Promise<void> {
    BookStore.context = context;
    if (!BookStore.initPromise) {
      BookStore.initPromise = preferences.getPreferences(context, { name: STORE_NAME })
        .then((store: preferences.Preferences) => {
          BookStore.store = store;
        })
        .catch((err: BusinessError) => {
          BookStore.initPromise = null;
          hilog.error(0x0000, TAG, 'init failed: %{public}s', JSON.stringify(err));
          throw new Error(`BookStore init failed: ${err.message}`);
        });
    }
    return BookStore.initPromise;
  }

  private static async ensureReady(): Promise<preferences.Preferences> {
    if (!BookStore.store) {
      await BookStore.init(BookStore.requireContext());
    }
    return BookStore.store as preferences.Preferences;
  }

  /** 读取附加键值（供直连适配器保存登录态、设备号等） */
  static async getKV(key: string, fallback: string): Promise<string> {
    const store: preferences.Preferences = await BookStore.ensureReady();
    try {
      const value: string = await store.get(key, fallback) as string;
      return typeof value === 'string' ? value : fallback;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'getKV failed');
      return fallback;
    }
  }

  /** 写入附加键值并立即落盘 */
  static async setKV(key: string, value: string): Promise<void> {
    const store: preferences.Preferences = await BookStore.ensureReady();
    try {
      await store.put(key, value);
      await store.flush();
    } catch (err) {
      hilog.warn(0x0000, TAG, 'setKV failed');
    }
  }

  static requireContext(): common.UIAbilityContext {
    if (!BookStore.context) {
      throw new Error('BookStore 尚未初始化');
    }
    return BookStore.context as common.UIAbilityContext;
  }

  static bookDir(context: common.UIAbilityContext, bookId: string): string {
    return `${context.filesDir}/books/${bookId}`;
  }

  static async ensureBookDir(context: common.UIAbilityContext, bookId: string): Promise<string> {
    const dir: string = BookStore.bookDir(context, bookId);
    // mkdirSync 在目录已存在时会抛 13900015 File exists，因此先判断再创建，保证可重复调用
    try {
      if (!fs.accessSync(dir)) {
        const parent: string = `${context.filesDir}/books`;
        if (!fs.accessSync(parent)) {
          fs.mkdirSync(parent, true);
        }
        fs.mkdirSync(dir, true);
      }
    } catch (err) {
      let exists: boolean = false;
      try {
        exists = fs.accessSync(dir);
      } catch (checkErr) {
        exists = false;
      }
      if (!exists) {
        hilog.error(0x0000, TAG, 'ensureBookDir failed: %{public}s', JSON.stringify(err));
        throw new Error('创建书籍目录失败');
      }
    }
    return dir;
  }

  static async getBooks(): Promise<BookItem[]> {
    const store: preferences.Preferences = await BookStore.ensureReady();
    try {
      const raw: string = await store.get(KEY_BOOKS, '[]') as string;
      return JSON.parse(raw) as BookItem[];
    } catch (err) {
      hilog.error(0x0000, TAG, 'getBooks failed');
      return [];
    }
  }

  static async saveBooks(books: BookItem[]): Promise<void> {
    const store: preferences.Preferences = await BookStore.ensureReady();
    try {
      await store.put(KEY_BOOKS, JSON.stringify(books));
      await store.flush();
    } catch (err) {
      hilog.error(0x0000, TAG, 'saveBooks failed: %{public}s', JSON.stringify(err));
      throw new Error('保存书架失败');
    }
  }

  static async saveBook(book: BookItem): Promise<void> {
    const books: BookItem[] = await BookStore.getBooks();
    const idx: number = books.findIndex((item: BookItem) => item.id === book.id);
    if (idx >= 0) {
      books[idx] = book;
    } else {
      books.unshift(book);
    }
    await BookStore.saveBooks(books);
  }

  static async removeBook(bookId: string): Promise<void> {
    const books: BookItem[] = await BookStore.getBooks();
    const remain: BookItem[] = books.filter((item: BookItem) => item.id !== bookId);
    await BookStore.saveBooks(remain);
    const dir: string = BookStore.bookDir(BookStore.requireContext(), bookId);
    try {
      const files: string[] = fs.listFileSync(dir);
      for (let i: number = 0; i < files.length; i++) {
        fs.unlinkSync(`${dir}/${files[i]}`);
      }
      fs.rmdirSync(dir);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'remove book files failed');
    }
  }

  /**
   * 读取书源，并对历史版本持久化数据做结构迁移。
   * 旧版书源只有 name/baseUrl/search/catalog/content，直接按 BookSource 使用会因
   * ruleSearch/ruleToc/ruleContent 为 undefined 导致书源管理页渲染崩溃。
   */
  static async getSources(): Promise<BookSource[]> {
    const store: preferences.Preferences = await BookStore.ensureReady();
    let raw: string = '[]';
    try {
      raw = await store.get(KEY_SOURCES, '[]') as string;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'getSources failed, use empty list');
      return [];
    }
    let parsed: Object;
    try {
      parsed = JSON.parse(raw) as Object;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'parse sources failed, use empty list');
      return [];
    }
    if (!(parsed instanceof Array)) {
      hilog.warn(0x0000, TAG, 'sources is not an array, use empty list');
      return [];
    }
    const result: BookSource[] = [];
    let migrated: boolean = false;
    for (let i: number = 0; i < parsed.length; i++) {
      const item: Object = parsed[i] as Object;
      const normalized: BookSource | null = BookStore.normalizeSource(item);
      if (normalized === null) {
        hilog.warn(0x0000, TAG, 'skip invalid source at index %{public}d', i);
        migrated = true;
        continue;
      }
      const rawRec: Record<string, Object> = item as Record<string, Object>;
      if (rawRec['bookSourceName'] === undefined || rawRec['bookSourceUrl'] === undefined ||
        rawRec['ruleSearch'] === undefined || rawRec['ruleToc'] === undefined ||
        rawRec['ruleContent'] === undefined || rawRec['enabled'] === undefined) {
        migrated = true;
      }
      result.push(normalized);
    }
    if (migrated) {
      try {
        await store.put(KEY_SOURCES, JSON.stringify(result));
        await store.flush();
      } catch (err) {
        hilog.warn(0x0000, TAG, 'persist migrated sources failed');
      }
    }
    return result;
  }

  static async saveSources(sources: BookSource[]): Promise<void> {
    const store: preferences.Preferences = await BookStore.ensureReady();
    // 校验状态属于 UI 态，不写入持久化配置
    const clean: BookSource[] = [];
    for (let i: number = 0; i < sources.length; i++) {
      clean.push(withCheckState(sources[i], undefined));
    }
    try {
      await store.put(KEY_SOURCES, JSON.stringify(clean));
      await store.flush();
    } catch (err) {
      hilog.error(0x0000, TAG, 'saveSources failed: %{public}s', JSON.stringify(err));
      throw new Error('保存书源失败');
    }
  }

  /**
   * 从本地文件选择书源配置并解析。支持单个书源对象、书源数组，或 { "sources": [...] } 包装。
   */
  static async pickAndParseSources(): Promise<BookSource[]> {
    const context: common.UIAbilityContext = BookStore.requireContext();
    const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 1;
    options.fileSuffixFilters = ['书源文件 (.json, .txt)|.json,.txt', '所有文件|.*'];
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
    let uris: Array<string>;
    try {
      uris = await docPicker.select(options);
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : String(err);
      if (msg.indexOf('Cancel') >= 0 || msg.indexOf('cancel') >= 0) {
        return [];
      }
      hilog.error(0x0000, TAG, 'pick source file failed: %{public}s', msg);
      throw new Error('选择书源文件失败');
    }
    if (uris.length === 0) {
      return [];
    }
    const raw: string = await BookStore.readUriText(uris[0]);
    return BookStore.parseSources(raw);
  }

  /**
   * DocumentViewPicker 返回的是文档 URI，不是沙箱路径；
   * readTextSync 只接受沙箱路径，必须用 openSync(URI) 打开后再分块读取。
   */
  private static async readUriText(uri: string): Promise<string> {
    let file: fs.File | null = null;
    const chunks: Uint8Array[] = [];
    let total: number = 0;
    try {
      file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      const CHUNK: number = 64 * 1024;
      while (true) {
        const buf: ArrayBuffer = new ArrayBuffer(CHUNK);
        const readLen: number = fs.readSync(file.fd, buf);
        if (readLen <= 0) {
          break;
        }
        chunks.push(new Uint8Array(buf, 0, readLen));
        total += readLen;
      }
    } catch (err) {
      hilog.error(0x0000, TAG, 'read source uri failed: %{public}s', JSON.stringify(err));
      throw new Error('读取书源文件失败，请确认文件可访问');
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file.fd);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close source file failed');
        }
      }
    }
    const merged: Uint8Array = new Uint8Array(total);
    let pos: number = 0;
    for (let i: number = 0; i < chunks.length; i++) {
      merged.set(chunks[i], pos);
      pos += chunks[i].length;
    }
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    const text: string = decoder.decodeToString(merged);
    return text.replace(/^\uFEFF/, '').trim();
  }

  /**
   * 解析 Legado（阅读 3.0）书源 JSON：支持单个对象、数组、{ "sources": [...] } 包装，
   * 兼容 ruleSearch / ruleToc / ruleContent 为 JSON 字符串或对象两种形式，并迁移旧版格式。
   */
  static parseSources(raw: string): BookSource[] {
    const cleaned: string = raw.replace(/^\uFEFF/, '').trim();
    let root: Object;
    try {
      root = JSON.parse(cleaned) as Object;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'parse sources json failed: %{public}s', JSON.stringify(err));
      throw new Error('书源配置不是合法的 JSON（请确认是 Legado 导出的 .json 文件，而不是分享链接文本）');
    }
    const arr: Object[] = [];
    if (root instanceof Array) {
      for (let i: number = 0; i < root.length; i++) {
        arr.push(root[i] as Object);
      }
    } else if (root !== null && typeof root === 'object') {
      const wrapped: Object | undefined = (root as Record<string, Object>)['sources'];
      if (wrapped instanceof Array) {
        for (let i: number = 0; i < wrapped.length; i++) {
          arr.push(wrapped[i] as Object);
        }
      } else {
        arr.push(root);
      }
    } else {
      arr.push(root);
    }
    const result: BookSource[] = [];
    for (let i: number = 0; i < arr.length; i++) {
      const source: BookSource | null = BookStore.normalizeSource(arr[i]);
      if (source !== null) {
        result.push(source);
      }
    }
    return result;
  }

  private static strField(rec: Record<string, Object>, key: string): string {
    const value: Object | undefined = rec[key];
    return typeof value === 'string' ? value as string : '';
  }

  private static numField(rec: Record<string, Object>, key: string, fallback: number): number {
    const value: Object | undefined = rec[key];
    return typeof value === 'number' ? value as number : fallback;
  }

  private static boolField(rec: Record<string, Object>, key: string, fallback: boolean): boolean {
    const value: Object | undefined = rec[key];
    return typeof value === 'boolean' ? value as boolean : fallback;
  }

  private static asRuleObject(value: Object | undefined): Record<string, Object> {
    if (value === undefined || value === null) {
      const empty: Record<string, Object> = {};
      return empty;
    }
    if (typeof value === 'string') {
      try {
        const parsed: Object = JSON.parse(value as string) as Object;
        if (parsed !== null && typeof parsed === 'object') {
          return parsed as Record<string, Object>;
        }
      } catch (err) {
        hilog.warn(0x0000, TAG, 'parse rule JSON string failed');
      }
      const empty: Record<string, Object> = {};
      return empty;
    }
    return value as Record<string, Object>;
  }

  private static legacyListRule(rec: Record<string, Object>): string {
    if (BookStore.strField(rec, 'itemRegex').length > 0) {
      return ':' + BookStore.strField(rec, 'itemRegex');
    }
    const type: string = BookStore.strField(rec, 'type');
    const path: string = BookStore.strField(rec, 'listPath');
    if (type === 'json' && path.length > 0) {
      const keys: string[] = path.split(',');
      let out: string = '$';
      for (let i: number = 0; i < keys.length; i++) {
        out += `.${keys[i].trim()}`;
      }
      return `${out}[*]`;
    }
    return '';
  }

  private static legacyFieldRule(rec: Record<string, Object>, key: string): string {
    const group: string = BookStore.strField(rec, key);
    if (group.length > 0) {
      return `$${group}`;
    }
    return '';
  }

  private static normalizeSource(obj: Object): BookSource | null {
    if (obj === null || typeof obj !== 'object') {
      return null;
    }
    const item: Record<string, Object> = obj as Record<string, Object>;
    const isLegacy: boolean = item['search'] instanceof Object && item['bookSourceName'] === undefined;
    const name: string = isLegacy
      ? BookStore.strField(item, 'name')
      : BookStore.strField(item, 'bookSourceName');
    const baseUrl: string = isLegacy
      ? BookStore.strField(item, 'baseUrl')
      : BookStore.strField(item, 'bookSourceUrl');
    if (name.length === 0 || baseUrl.length === 0) {
      return null;
    }
    const id: string = BookStore.strField(item, 'id');
    const searchRec: Record<string, Object> = isLegacy
      ? BookStore.asRuleObject(item['search'])
      : BookStore.asRuleObject(item['ruleSearch']);
    const bookInfoRec: Record<string, Object> = isLegacy
      ? BookStore.asRuleObject(item['content'])
      : BookStore.asRuleObject(item['ruleBookInfo']);
    const tocRec: Record<string, Object> = isLegacy
      ? BookStore.asRuleObject(item['catalog'])
      : BookStore.asRuleObject(item['ruleToc']);
    const contentRec: Record<string, Object> = isLegacy
      ? BookStore.asRuleObject(item['content'])
      : BookStore.asRuleObject(item['ruleContent']);
    let exploreRec: Record<string, Object> = {};
    if (!isLegacy) {
      exploreRec = BookStore.asRuleObject(item['ruleExplore']);
    }

    let searchUrl: string = BookStore.strField(item, 'searchUrl');
    const ruleSearch: LegadoRuleSearch = {};
    const ruleExplore: LegadoRuleExplore = {};
    const ruleBookInfo: LegadoRuleBookInfo = {};
    const ruleToc: LegadoRuleToc = {};
    const ruleContent: LegadoRuleContent = {};

    if (isLegacy) {
      searchUrl = BookStore.strField(searchRec, 'url');
      ruleSearch.bookList = BookStore.legacyListRule(searchRec);
      ruleSearch.name = BookStore.legacyFieldRule(searchRec, 'titleKey');
      ruleSearch.author = BookStore.legacyFieldRule(searchRec, 'authorKey');
      ruleSearch.bookUrl = BookStore.legacyFieldRule(searchRec, 'urlKey');
      ruleToc.chapterList = BookStore.legacyListRule(tocRec);
      ruleToc.chapterName = BookStore.legacyFieldRule(tocRec, 'titleKey');
      ruleToc.chapterUrl = BookStore.legacyFieldRule(tocRec, 'urlKey');
      const cType: string = BookStore.strField(contentRec, 'type');
      const cKey: string = BookStore.strField(contentRec, 'contentKey');
      const cRegex: string = BookStore.strField(contentRec, 'contentRegex');
      ruleContent.content = cType === 'json' && cKey.length > 0 ? `$.${cKey.split(',').join('.')}` : cRegex;
      ruleContent.replaceRegex = BookStore.strField(contentRec, 'removeRegex');
    } else {
      ruleSearch.bookList = BookStore.strField(searchRec, 'bookList');
      ruleSearch.name = BookStore.strField(searchRec, 'name');
      ruleSearch.author = BookStore.strField(searchRec, 'author');
      ruleSearch.bookUrl = BookStore.strField(searchRec, 'bookUrl');
      ruleSearch.kind = BookStore.strField(searchRec, 'kind');
      ruleSearch.wordCount = BookStore.strField(searchRec, 'wordCount');
      ruleSearch.lastChapter = BookStore.strField(searchRec, 'lastChapter');
      ruleSearch.intro = BookStore.strField(searchRec, 'intro');
      ruleSearch.coverUrl = BookStore.strField(searchRec, 'coverUrl');
      ruleExplore.bookList = BookStore.strField(exploreRec, 'bookList');
      ruleExplore.name = BookStore.strField(exploreRec, 'name');
      ruleExplore.author = BookStore.strField(exploreRec, 'author');
      ruleExplore.bookUrl = BookStore.strField(exploreRec, 'bookUrl');
      ruleExplore.kind = BookStore.strField(exploreRec, 'kind');
      ruleExplore.wordCount = BookStore.strField(exploreRec, 'wordCount');
      ruleExplore.lastChapter = BookStore.strField(exploreRec, 'lastChapter');
      ruleExplore.intro = BookStore.strField(exploreRec, 'intro');
      ruleExplore.coverUrl = BookStore.strField(exploreRec, 'coverUrl');
      ruleBookInfo.name = BookStore.strField(bookInfoRec, 'name');
      ruleBookInfo.author = BookStore.strField(bookInfoRec, 'author');
      ruleBookInfo.tocUrl = BookStore.strField(bookInfoRec, 'tocUrl');
      ruleBookInfo.kind = BookStore.strField(bookInfoRec, 'kind');
      ruleBookInfo.wordCount = BookStore.strField(bookInfoRec, 'wordCount');
      ruleBookInfo.lastChapter = BookStore.strField(bookInfoRec, 'lastChapter');
      ruleBookInfo.intro = BookStore.strField(bookInfoRec, 'intro');
      ruleBookInfo.coverUrl = BookStore.strField(bookInfoRec, 'coverUrl');
      ruleToc.chapterList = BookStore.strField(tocRec, 'chapterList');
      ruleToc.chapterName = BookStore.strField(tocRec, 'chapterName');
      ruleToc.chapterUrl = BookStore.strField(tocRec, 'chapterUrl');
      ruleToc.isVip = BookStore.strField(tocRec, 'isVip');
      ruleToc.updateTime = BookStore.strField(tocRec, 'updateTime');
      ruleContent.content = BookStore.strField(contentRec, 'content');
      ruleContent.nextContentUrl = BookStore.strField(contentRec, 'nextContentUrl');
      ruleContent.sourceRegex = BookStore.strField(contentRec, 'sourceRegex');
      ruleContent.replaceRegex = BookStore.strField(contentRec, 'replaceRegex');
      ruleContent.webJs = BookStore.strField(contentRec, 'webJs');
      ruleContent.imageStyle = BookStore.strField(contentRec, 'imageStyle');
      ruleContent.payAction = BookStore.strField(contentRec, 'payAction');
    }

    const source: BookSource = {
      id: id.length > 0 ? id : createBookId(),
      bookSourceName: name,
      bookSourceUrl: baseUrl,
      bookSourceType: BookStore.numField(item, 'bookSourceType', 0),
      bookSourceGroup: BookStore.strField(item, 'bookSourceGroup'),
      bookSourceComment: BookStore.strField(item, 'bookSourceComment'),
      enabled: BookStore.boolField(item, 'enabled', true),
      enabledExplore: BookStore.boolField(item, 'enabledExplore', false),
      exploreUrl: BookStore.strField(item, 'exploreUrl'),
      searchUrl: searchUrl,
      header: BookStore.strField(item, 'header'),
      jsLib: BookStore.strField(item, 'jsLib'),
      loginUrl: BookStore.strField(item, 'loginUrl'),
      loginUi: BookStore.strField(item, 'loginUi'),
      loginCheckJs: BookStore.strField(item, 'loginCheckJs'),
      bookUrlPattern: BookStore.strField(item, 'bookUrlPattern'),
      respondTime: BookStore.numField(item, 'respondTime', 0),
      weight: BookStore.numField(item, 'weight', 0),
      customOrder: BookStore.numField(item, 'customOrder', 0),
      lastUpdateTime: BookStore.numField(item, 'lastUpdateTime', 0),
      ruleSearch: ruleSearch,
      ruleExplore: ruleExplore,
      ruleBookInfo: ruleBookInfo,
      ruleToc: ruleToc,
      ruleContent: ruleContent
    };
    return source;
  }

  /** 是否为已内置直连适配的聚合书源（规则全为 JS 脚本，不走通用规则引擎） */
  static isGuangyuSource(source: BookSource | undefined): boolean {
    if (source === undefined || source === null) {
      return false;
    }
    const name: string = source.bookSourceName ?? '';
    const url: string = source.bookSourceUrl ?? '';
    return name.indexOf('光遇聚合') >= 0 || url.indexOf('光遇聚合') >= 0 ||
      url.toLowerCase().indexOf('qingtian618.com') >= 0;
  }

  /** 检查书源是否包含当前不支持的 JS / WebView 规则（对残缺对象保持安全） */
  static hasUnsupportedJs(source: BookSource): boolean {
    if (source === null || source === undefined) {
      return false;
    }
    // 这些字段本身就是 JS 代码，即使不含 @js:/<js> 标记也应标为不支持
    if ((source.jsLib ?? '').trim().length > 0 ||
      (source.loginCheckJs ?? '').trim().length > 0 ||
      (source.ruleContent?.webJs ?? '').trim().length > 0) {
      return true;
    }
    const rules: (string | undefined)[] = [
      source.jsLib, source.loginUrl, source.loginCheckJs, source.exploreUrl,
      source.ruleSearch?.bookList, source.ruleSearch?.name, source.ruleSearch?.author,
      source.ruleSearch?.bookUrl, source.ruleBookInfo?.tocUrl,
      source.ruleToc?.chapterList, source.ruleToc?.chapterName, source.ruleToc?.chapterUrl,
      source.ruleContent?.content, source.ruleContent?.nextContentUrl, source.ruleContent?.webJs
    ];
    for (let i: number = 0; i < rules.length; i++) {
      if (LegadoRule.hasJs(rules[i])) {
        return true;
      }
    }
    return false;
  }

  /**
   * 合并导入的书源：按 id 或 bookSourceName+bookSourceUrl 识别同一书源，保留原 id 与启用状态，
   * 避免已加入书架的在线书籍因 sourceId 变化而失联。
   */
  static async mergeSources(incoming: BookSource[]): Promise<SourceImportResult> {
    const current: BookSource[] = await BookStore.getSources();
    let added: number = 0;
    let updated: number = 0;
    let skipped: number = 0;
    let jsSkipped: number = 0;
    for (let i: number = 0; i < incoming.length; i++) {
      const item: BookSource = incoming[i];
      const byId: number = current.findIndex((s: BookSource) => s.id === item.id);
      const byName: number = current.findIndex(
        (s: BookSource) => s.bookSourceName === item.bookSourceName && s.bookSourceUrl === item.bookSourceUrl
      );
      const idx: number = byId >= 0 ? byId : byName;
      if (idx >= 0) {
        if (JSON.stringify(current[idx]) === JSON.stringify(item)) {
          skipped++;
          continue;
        }
        item.id = current[idx].id;
        item.enabled = current[idx].enabled;
        current[idx] = item;
        updated++;
      } else {
        current.push(item);
        added++;
      }
      if (BookStore.hasUnsupportedJs(item) && !BookStore.isGuangyuSource(item)) {
        jsSkipped++;
      }
    }
    if (added > 0 || updated > 0) {
      await BookStore.saveSources(current);
    }
    return { added: added, updated: updated, skipped: skipped, jsSkipped: jsSkipped };
  }

  /**
   * 同步读取外观模式（供 EntryAbility 在创建窗口内容前决定首帧明暗与色彩模式）。
   * 旧版本只有手动夜间开关：开过夜的迁移为固定深色，否则升级为「跟随系统」。
   */
  static readThemeModeSync(context: common.Context): string {
    try {
      const store: preferences.Preferences = preferences.getPreferencesSync(context, { name: STORE_NAME });
      const raw: string = store.getSync(KEY_SETTINGS, '') as string;
      if (typeof raw === 'string' && raw.length > 0) {
        const parsed: ReaderSettings = JSON.parse(raw) as ReaderSettings;
        return BookStore.normalizeThemeMode(parsed);
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'readThemeModeSync failed');
    }
    return 'system';
  }

  private static normalizeThemeMode(settings: ReaderSettings): string {
    const mode: string = settings.themeMode;
    if (typeof mode === 'string' && (mode === 'system' || mode === 'light' || mode === 'dark')) {
      return mode;
    }
    return settings.nightMode === true ? 'dark' : 'system';
  }

  static async getSettings(): Promise<ReaderSettings> {
    const store: preferences.Preferences = await BookStore.ensureReady();
    try {
      const raw: string = await store.get(KEY_SETTINGS, '') as string;
      if (raw.length > 0) {
        const parsed: ReaderSettings = JSON.parse(raw) as ReaderSettings;
        parsed.themeMode = BookStore.normalizeThemeMode(parsed);
        return parsed;
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'getSettings failed, use default');
    }
    return defaultReaderSettings();
  }

  static async saveSettings(settings: ReaderSettings): Promise<void> {
    const store: preferences.Preferences = await BookStore.ensureReady();
    try {
      await store.put(KEY_SETTINGS, JSON.stringify(settings));
      await store.flush();
    } catch (err) {
      hilog.error(0x0000, TAG, 'saveSettings failed: %{public}s', JSON.stringify(err));
      throw new Error('保存阅读设置失败');
    }
  }

  /**
   * 通过系统文件选择器导入本地书籍，并复制到应用沙箱的独立目录。
   * Reader Kit 要求每本书位于不同目录，因此以 bookId 建子目录。
   */
  static async importLocalBooks(): Promise<BookItem[]> {
    const context: common.UIAbilityContext = BookStore.requireContext();
    const options: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    options.maxSelectNumber = 10;
    options.fileSuffixFilters = ['电子书|.txt,.epub,.mobi,.azw,.azw3'];
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(context);
    const uris: Array<string> = await docPicker.select(options);
    const imported: BookItem[] = [];
    for (let i: number = 0; i < uris.length; i++) {
      try {
        const book: BookItem = await BookStore.importFromUri(uris[i], context);
        imported.push(book);
      } catch (err) {
        hilog.error(0x0000, TAG, 'import one file failed: %{public}s', JSON.stringify(err));
      }
    }
    if (imported.length > 0) {
      const books: BookItem[] = await BookStore.getBooks();
      for (let j: number = 0; j < imported.length; j++) {
        books.unshift(imported[j]);
      }
      await BookStore.saveBooks(books);
    }
    return imported;
  }

  static async importFromUri(uri: string, context: common.UIAbilityContext): Promise<BookItem> {
    const decoded: string = decodeURIComponent(uri);
    const parts: string[] = decoded.split('/');
    const fileName: string = parts[parts.length - 1].split('?')[0];
    const dot: number = fileName.lastIndexOf('.');
    const ext: string = dot > 0 ? fileName.substring(dot + 1).toLowerCase() : 'txt';
    if (SUPPORTED_EXT.indexOf(ext) < 0) {
      throw new Error(`不支持的格式：${ext}`);
    }
    const title: string = dot > 0 ? fileName.substring(0, dot) : fileName;
    const id: string = createBookId();
    const dir: string = await BookStore.ensureBookDir(context, id);
    const dest: string = `${dir}/book.${ext}`;
    if (ext === 'txt') {
      await BookStore.importTxtAsUtf8(uri, dest);
    } else {
      await BookStore.copyFile(uri, dest);
    }
    let coverPath: string = '';
    if (ext !== 'txt') {
      // 尝试读取内嵌封面，失败不影响导入；未读到时会在首次打开时再试
      try {
        const handler: bookParser.BookParserHandler = await bookParser.getDefaultHandler(dest);
        const info: bookParser.BookInfo = handler.getBookInfo();
        if (info !== undefined && info !== null && typeof info.bookCoverImage === 'string') {
          coverPath = info.bookCoverImage;
        }
      } catch (err) {
        hilog.warn(0x0000, TAG, 'read local cover failed');
      }
    }
    const now: number = Date.now();
    const book: BookItem = {
      id: id,
      title: title,
      author: '本地导入',
      sourceType: BookSourceType.LOCAL,
      filePath: dest,
      format: ext,
      originUri: uri,
      addedAt: now,
      lastReadAt: now,
      progress: emptyProgress(),
      sourceId: '',
      catalogUrl: '',
      chapters: [],
      coverColor: COVER_COLORS[Math.floor(Math.random() * COVER_COLORS.length)],
      coverUrl: coverPath
    };
    return book;
  }

  /**
   * Reader Kit 的 TXT 解析固定按 UTF-8 读取，GBK/GB18030/UTF-16 编码的中文小说会乱码。
   * 导入时先检测编码并统一转码为无 BOM 的 UTF-8；无法识别时保留原始字节，避免破坏文件。
   */
  /** 只读取文件头部有限字节，用于快速判断编码，避免每次打开整本解码阻塞 UI */
  private static readHeadBytes(path: string, limit: number): Uint8Array {
    let file: fs.File | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const buf: ArrayBuffer = new ArrayBuffer(limit);
      const n: number = fs.readSync(file.fd, buf);
      return n > 0 ? new Uint8Array(buf, 0, n) : new Uint8Array(0);
    } catch (err) {
      return new Uint8Array(0);
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file.fd);
        } catch (closeErr) {
          // 忽略关闭失败
        }
      }
    }
  }

  /** 采样检测编码：UTF-8 无 BOM 时无需重写，直接交给排版引擎 */
  private static probeTxtEncoding(path: string): DecodedTxt | null {
    const head: Uint8Array = BookStore.readHeadBytes(path, 64 * 1024);
    if (head.length === 0) {
      return null;
    }
    // 末尾回退最多 3 字节，避免截断多字节字符导致严格 UTF-8 误判
    const usable: number = Math.max(0, head.length - 3);
    return BookStore.decodeTxtBytes(head.subarray(0, usable));
  }

  private static async importTxtAsUtf8(srcUri: string, destPath: string): Promise<void> {
    const probe: DecodedTxt | null = BookStore.probeTxtEncoding(srcUri);
    if (probe !== null && !probe.needRewrite) {
      await BookStore.copyFile(srcUri, destPath);
      return;
    }
    let src: fs.File | null = null;
    let text: string | null = null;
    const CHUNK: number = 64 * 1024;
    try {
      src = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
      const chunks: Uint8Array[] = [];
      let total: number = 0;
      while (true) {
        const buf: ArrayBuffer = new ArrayBuffer(CHUNK);
        const n: number = fs.readSync(src.fd, buf);
        if (n <= 0) {
          break;
        }
        chunks.push(new Uint8Array(buf, 0, n));
        total += n;
      }
      const bytes: Uint8Array = new Uint8Array(total);
      let offset: number = 0;
      for (let i: number = 0; i < chunks.length; i++) {
        bytes.set(chunks[i], offset);
        offset += chunks[i].length;
      }
      const decoded: DecodedTxt | null = BookStore.decodeTxtBytes(bytes);
      if (decoded !== null) {
        text = decoded.text;
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'decode txt failed, keep original bytes');
    } finally {
      if (src !== null) {
        try {
          fs.closeSync(src.fd);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close txt source failed');
        }
      }
    }
    if (text === null) {
      await BookStore.copyFile(srcUri, destPath);
      return;
    }
    let dst: fs.File | null = null;
    try {
      dst = fs.openSync(destPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(dst.fd, text);
    } catch (err) {
      hilog.error(0x0000, TAG, 'write utf8 txt failed: %{public}s', JSON.stringify(err));
      throw new Error('写入书籍文件失败');
    } finally {
      if (dst !== null) {
        try {
          fs.closeSync(dst.fd);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close txt target failed');
        }
      }
    }
  }

  /**
   * 打开本地 TXT 前确保文件为 UTF-8，仅修复旧版本导入的 GBK / BOM 书籍。
   * 已检查过的书标记后跳过；UTF-8 文件只采样 64KB，避免整本解码拖慢排版。
   */
  static async ensureTxtUtf8(filePath: string, bookId: string): Promise<void> {
    const key: string = `txt_utf8_checked_${bookId}`;
    if (bookId.length === 0 || BookStore.checkedTxtKeys.has(key) || await BookStore.getKV(key, '0') === '1') {
      if (bookId.length > 0) {
        BookStore.checkedTxtKeys.add(key);
      }
      return;
    }
    const probe: DecodedTxt | null = BookStore.probeTxtEncoding(filePath);
    if (probe === null || !probe.needRewrite) {
      BookStore.checkedTxtKeys.add(key);
      await BookStore.setKV(key, '1');
      return;
    }
    if (await BookStore.rewriteTxtAsUtf8(filePath)) {
      BookStore.checkedTxtKeys.add(key);
      await BookStore.setKV(key, '1');
    }
  }

  /** 整本重编码为无 BOM UTF-8，仅用于确认是 GBK / BOM 的旧书 */
  private static async rewriteTxtAsUtf8(filePath: string): Promise<boolean> {
    let file: fs.File | null = null;
    let bytes: Uint8Array = new Uint8Array(0);
    const CHUNK: number = 64 * 1024;
    try {
      file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      const chunks: Uint8Array[] = [];
      let total: number = 0;
      while (true) {
        const buf: ArrayBuffer = new ArrayBuffer(CHUNK);
        const n: number = fs.readSync(file.fd, buf);
        if (n <= 0) {
          break;
        }
        chunks.push(new Uint8Array(buf, 0, n));
        total += n;
      }
      bytes = new Uint8Array(total);
      let offset: number = 0;
      for (let i: number = 0; i < chunks.length; i++) {
        bytes.set(chunks[i], offset);
        offset += chunks[i].length;
      }
    } catch (err) {
      hilog.warn(0x0000, TAG, 'read txt for encoding check failed');
      return false;
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file.fd);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close txt check file failed');
        }
      }
    }
    const decoded: DecodedTxt | null = BookStore.decodeTxtBytes(bytes);
    if (decoded === null || !decoded.needRewrite) {
      return false;
    }
    let dst: fs.File | null = null;
    try {
      dst = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(dst.fd, decoded.text);
      return true;
    } catch (err) {
      hilog.warn(0x0000, TAG, 'rewrite txt to utf8 failed');
      return false;
    } finally {
      if (dst !== null) {
        try {
          fs.closeSync(dst.fd);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close txt rewrite file failed');
        }
      }
    }
  }

  private static decodeTxtBytes(bytes: Uint8Array): DecodedTxt | null {
    if (bytes.length >= 3 && bytes[0] === 0xEF && bytes[1] === 0xBB && bytes[2] === 0xBF) {
      const text: string = util.TextDecoder.create('utf-8').decodeToString(bytes.subarray(3));
      return { text: text, needRewrite: true };
    }
    if (bytes.length >= 2 && bytes[0] === 0xFF && bytes[1] === 0xFE) {
      const text: string = util.TextDecoder.create('utf-16le').decodeToString(bytes.subarray(2));
      return { text: text, needRewrite: true };
    }
    if (bytes.length >= 2 && bytes[0] === 0xFE && bytes[1] === 0xFF) {
      const text: string = util.TextDecoder.create('utf-16be').decodeToString(bytes.subarray(2));
      return { text: text, needRewrite: true };
    }
    try {
      const text: string = util.TextDecoder.create('utf-8', { fatal: true, ignoreBOM: true }).decodeToString(bytes);
      return { text: text, needRewrite: false };
    } catch (err) {
      // 严格 UTF-8 解码失败，按中文小说常见的 GBK / GB18030 解析
    }
    try {
      const text: string = util.TextDecoder.create('gb18030', { fatal: true }).decodeToString(bytes);
      return { text: text, needRewrite: true };
    } catch (err) {
      try {
        const text: string = util.TextDecoder.create('gb18030').decodeToString(bytes);
        return { text: text, needRewrite: true };
      } catch (innerErr) {
        return null;
      }
    }
  }

  private static async copyFile(srcUri: string, destPath: string): Promise<void> {
    let src: fs.File | null = null;
    let dst: fs.File | null = null;
    try {
      src = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
      dst = fs.openSync(destPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      const buffer: ArrayBuffer = new ArrayBuffer(64 * 1024);
      let readLen: number = fs.readSync(src.fd, buffer);
      while (readLen > 0) {
        fs.writeSync(dst.fd, buffer, { offset: 0, length: readLen });
        readLen = fs.readSync(src.fd, buffer);
      }
    } catch (err) {
      hilog.error(0x0000, TAG, 'copyFile failed: %{public}s', JSON.stringify(err));
      throw new Error('复制书籍文件失败');
    } finally {
      if (src !== null) {
        try {
          fs.closeSync(src.fd);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close source file failed');
        }
      }
      if (dst !== null) {
        try {
          fs.closeSync(dst.fd);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close target file failed');
        }
      }
    }
  }

  /**
   * 将在线章节正文写成独立 TXT 文件，交给 Reader Kit 统一排版。
   */
  static async writeChapterCache(
    bookId: string,
    chapterIndex: number,
    title: string,
    content: string
  ): Promise<string> {
    const context: common.UIAbilityContext = BookStore.requireContext();
    const dir: string = await BookStore.ensureBookDir(context, bookId);
    const path: string = `${dir}/chapter-${chapterIndex}.txt`;
    let file: fs.File | null = null;
    try {
      file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      const text: string = `${title}\n\n${content}`;
      fs.writeSync(file.fd, text);
    } catch (err) {
      hilog.error(0x0000, TAG, 'writeChapterCache failed: %{public}s', JSON.stringify(err));
      throw new Error('写入章节缓存失败');
    } finally {
      if (file !== null) {
        try {
          fs.closeSync(file.fd);
        } catch (err) {
          hilog.warn(0x0000, TAG, 'close chapter file failed');
        }
      }
    }
    return path;
  }

  /** 读取已缓存的在线章节正文；未缓存时返回空串 */
  static async readChapterCache(bookId: string, chapterIndex: number): Promise<string> {
    const context: common.UIAbilityContext = BookStore.requireContext();
    const path: string = `${BookStore.bookDir(context, bookId)}/chapter-${chapterIndex}.txt`;
    try {
      if (!fs.accessSync(path)) {
        return '';
      }
      return fs.readTextSync(path);
    } catch (err) {
      hilog.warn(0x0000, TAG, 'readChapterCache miss: %{public}s', `${chapterIndex}`);
      return '';
    }
  }

  /** 清理在线章节正文缓存；下次阅读对应章节时会重新抓取 */
  static async clearOnlineChapterCache(): Promise<number> {
    const context: common.UIAbilityContext = BookStore.requireContext();
    const books: BookItem[] = await BookStore.getBooks();
    let cleared: number = 0;
    for (let i: number = 0; i < books.length; i++) {
      if (books[i].sourceType !== BookSourceType.ONLINE) {
        continue;
      }
      const dir: string = BookStore.bookDir(context, books[i].id);
      try {
        const files: string[] = fs.listFileSync(dir);
        for (let j: number = 0; j < files.length; j++) {
          if (files[j].startsWith('chapter-') && files[j].endsWith('.txt')) {
            fs.unlinkSync(`${dir}/${files[j]}`);
            cleared++;
          }
        }
      } catch (err) {
        hilog.warn(0x0000, TAG, 'clear chapter cache failed for book %{public}s', books[i].id);
      }
    }
    return cleared;
  }

  static async createOnlineBook(
    title: string,
    author: string,
    sourceId: string,
    catalogUrl: string,
    chapters: ChapterItem[],
    coverUrl: string
  ): Promise<BookItem> {
    const context: common.UIAbilityContext = BookStore.requireContext();
    const id: string = createBookId();
    await BookStore.ensureBookDir(context, id);
    const now: number = Date.now();
    const book: BookItem = {
      id: id,
      title: title,
      author: author,
      sourceType: BookSourceType.ONLINE,
      filePath: '',
      format: 'txt',
      originUri: catalogUrl,
      addedAt: now,
      lastReadAt: now,
      progress: emptyProgress(),
      sourceId: sourceId,
      catalogUrl: catalogUrl,
      chapters: chapters,
      coverColor: COVER_COLORS[Math.floor(Math.random() * COVER_COLORS.length)],
      coverUrl: coverUrl
    };
    await BookStore.saveBook(book);
    return book;
  }
}
