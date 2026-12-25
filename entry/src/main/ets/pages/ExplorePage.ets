import { BookStore } from '../common/BookStore';
import { SourceEngine } from '../common/SourceEngine';
import { SourceManager } from '../components/SourceManager';
import { BookItem, BookSource, ExploreCategory, SearchResult, createBookId } from '../model/Book';

interface ExploreGroup {
  title: string;
  items: ExploreCategory[];
}

@Component
export struct ExplorePage {
  @State sources: BookSource[] = [];
  @State keyword: string = '';
  @State results: SearchResult[] = [];
  @State isSearching: boolean = false;
  @State isLoadingBook: boolean = false;
  @State viewMode: string = 'explore'; // explore | search | manage
  @State message: string = '';
  @State exploreSources: BookSource[] = [];
  @State activeSourceId: string = '';
  @State categories: ExploreCategory[] = [];
  @State groups: ExploreGroup[] = [];
  @State categoriesLoading: boolean = false;
  @State selectedUrl: string = '';
  @State selectedTitle: string = '';
  @State exploreResults: SearchResult[] = [];
  @State explorePage: number = 1;
  @State exploreLoading: boolean = false;

  private categoriesLoadedFor: string = '';

  aboutToAppear(): void {
    this.loadSources();
  }

  private async loadSources(): Promise<void> {
    let list: BookSource[] = await BookStore.getSources();
    if (list.length === 0) {
      list = [ExplorePage.sampleSource()];
      await BookStore.saveSources(list);
    }
    this.sources = list;
    this.refreshExploreSources();
  }

  private static sampleSource(): BookSource {
    return {
      id: createBookId(),
      bookSourceName: '示例书源（Legado 格式模板，请替换）',
      bookSourceUrl: 'https://example.com',
      bookSourceType: 0,
      enabled: false,
      searchUrl: 'https://example.com/api/search?keyword={{key}}',
      ruleSearch: {
        bookList: '$.data.list[*]',
        name: '$.name',
        author: '$.author',
        bookUrl: '$.url'
      },
      ruleBookInfo: {
        tocUrl: ''
      },
      ruleToc: {
        chapterList: '$.data.chapters[*]',
        chapterName: '$.title',
        chapterUrl: '$.url'
      },
      ruleContent: {
        content: '$.data.content'
      }
    };
  }

  private enabledSources(): BookSource[] {
    return this.sources.filter((s: BookSource) => s !== null && s !== undefined && s.enabled === true);
  }

  /** 可发现的书源：直连聚合源，或启用了发现且带 exploreUrl 的通用书源 */
  private refreshExploreSources(): void {
    const list: BookSource[] = [];
    for (let i: number = 0; i < this.sources.length; i++) {
      const s: BookSource = this.sources[i];
      if (s.enabled !== true) {
        continue;
      }
      if (BookStore.isGuangyuSource(s) ||
        (s.enabledExplore !== false && (s.exploreUrl ?? '').trim().length > 0)) {
        list.push(s);
      }
    }
    this.exploreSources = list;
    let active: string = '';
    for (let i: number = 0; i < list.length; i++) {
      if (list[i].id === this.activeSourceId) {
        active = list[i].id;
        break;
      }
    }
    this.activeSourceId = active.length > 0 ? active : (list.length > 0 ? list[0].id : '');
    this.loadCategories();
  }

  private switchExploreSource(id: string): void {
    if (this.activeSourceId === id) {
      return;
    }
    this.activeSourceId = id;
    this.selectedUrl = '';
    this.selectedTitle = '';
    this.exploreResults = [];
    this.categories = [];
    this.groups = [];
    this.message = '';
    this.categoriesLoadedFor = '';
    this.loadCategories();
  }

  private async loadCategories(): Promise<void> {
    if (this.activeSourceId.length === 0) {
      this.categories = [];
      this.groups = [];
      return;
    }
    if (this.categoriesLoadedFor === this.activeSourceId && this.categories.length > 0) {
      return;
    }
    const source: BookSource | undefined = this.sources.find((s: BookSource) => s.id === this.activeSourceId);
    if (source === undefined) {
      return;
    }
    this.categoriesLoading = true;
    try {
      const list: ExploreCategory[] = await SourceEngine.exploreCategories(source);
      this.categories = list;
      this.groups = ExplorePage.buildGroups(list);
      this.categoriesLoadedFor = this.activeSourceId;
      if (list.length === 0) {
        this.message = '该书源没有可用的发现分类';
      }
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '请求失败';
      this.message = `发现分类加载失败：${msg}`;
    } finally {
      this.categoriesLoading = false;
    }
  }

  /** 按发现页分组标题聚合分类，避免几百个分类平铺成一长条 */
  private static buildGroups(list: ExploreCategory[]): ExploreGroup[] {
    const out: ExploreGroup[] = [];
    for (let i: number = 0; i < list.length; i++) {
      const c: ExploreCategory = list[i];
      const name: string = c.group ?? '';
      let idx: number = -1;
      for (let j: number = 0; j < out.length; j++) {
        if (out[j].title === name) {
          idx = j;
          break;
        }
      }
      if (idx < 0) {
        const items: ExploreCategory[] = [];
        items.push(c);
        out.push({ title: name, items: items });
      } else {
        out[idx].items.push(c);
      }
    }
    return out;
  }

  private openCategory(c: ExploreCategory): void {
    this.selectedUrl = c.url;
    this.selectedTitle = c.title;
    this.exploreResults = [];
    this.explorePage = 1;
    this.message = '';
    this.loadExplore(c.url, 1, false);
  }

  private async loadExplore(url: string, page: number, append: boolean): Promise<void> {
    if (this.exploreLoading) {
      return;
    }
    const source: BookSource | undefined = this.sources.find((s: BookSource) => s.id === this.activeSourceId);
    if (source === undefined) {
      return;
    }
    this.exploreLoading = true;
    this.message = '';
    try {
      const found: SearchResult[] = await SourceEngine.explore(source, url, page, 20000);
      const merged: SearchResult[] = [];
      if (append) {
        for (let i: number = 0; i < this.exploreResults.length; i++) {
          merged.push(this.exploreResults[i]);
        }
      }
      for (let i: number = 0; i < found.length; i++) {
        merged.push(found[i]);
      }
      this.exploreResults = merged;
      this.explorePage = page;
      if (found.length === 0) {
        this.message = append ? '没有更多内容' : '该分类暂无内容';
      }
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '请求失败';
      this.message = `发现页加载失败：${msg}`;
    } finally {
      this.exploreLoading = false;
    }
  }

  private async doSearch(): Promise<void> {
    if (this.keyword.trim().length === 0 || this.isSearching) {
      return;
    }
    const enabled: BookSource[] = this.enabledSources();
    if (enabled.length === 0) {
      this.message = '请先在「书源管理」中启用至少一个书源';
      return;
    }
    this.isSearching = true;
    this.message = '';
    const all: SearchResult[] = [];
    for (let i: number = 0; i < enabled.length; i++) {
      try {
        const found: SearchResult[] = await SourceEngine.search(enabled[i], this.keyword.trim());
        for (let j: number = 0; j < found.length; j++) {
          all.push(found[j]);
        }
      } catch (err) {
        const msg: string = err instanceof Error ? err.message : '请求失败';
        this.message = `书源「${enabled[i].bookSourceName ?? '未命名书源'}」搜索失败：${msg}`;
      }
    }
    this.results = all;
    this.isSearching = false;
    if (all.length === 0 && this.message.length === 0) {
      this.message = '没有找到相关书籍';
    }
  }

  private async addToShelf(result: SearchResult): Promise<void> {
    if (this.isLoadingBook) {
      return;
    }
    const source: BookSource | undefined = this.sources.find(
      (s: BookSource) => s.id === result.sourceId
    );
    if (!source) {
      return;
    }
    this.isLoadingBook = true;
    try {
      const chapters = await SourceEngine.fetchCatalog(source, result.catalogUrl);
      if (chapters.length === 0) {
        this.message = '目录为空，无法加入书架';
        return;
      }
      const book: BookItem = await BookStore.createOnlineBook(
        result.title,
        result.author,
        source.id,
        result.catalogUrl,
        chapters,
        result.coverUrl ?? ''
      );
      AppStorage.setOrCreate('booksVersion', (AppStorage.get<number>('booksVersion') ?? 0) + 1);
      this.getUIContext().getPromptAction().showToast({ message: `《${book.title}》已加入书架` });
    } catch (err) {
      const msg: string = err instanceof Error ? err.message : '获取目录失败';
      this.message = `获取目录失败：${msg}`;
    } finally {
      this.isLoadingBook = false;
    }
  }

  @Builder
  resultCard(item: SearchResult): void {
    Row({ space: 12 }) {
      if ((item.coverUrl ?? '').length > 0) {
        Image(item.coverUrl ?? '')
          .width(40)
          .height(56)
          .objectFit(ImageFit.Cover)
          .borderRadius(4)
      }
      Column({ space: 4 }) {
        Text(item.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${item.author} · ${item.sourceName}`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Button('加入书架')
        .fontSize(12)
        .height(30)
        .padding({ left: 10, right: 10 })
        .backgroundColor($r('app.color.primary'))
        .onClick(() => {
          this.addToShelf(item);
        })
    }
    .width('100%')
    .padding(14)
    .borderRadius(8)
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  categoryView(): void {
    Column() {
      if (this.exploreSources.length > 1) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.exploreSources, (s: BookSource) => {
              Button(s.bookSourceName)
                .fontSize(12)
                .height(30)
                .padding({ left: 12, right: 12 })
                .backgroundColor(s.id === this.activeSourceId ? $r('app.color.primary') : $r('app.color.surface'))
                .fontColor(s.id === this.activeSourceId ? $r('app.color.on_primary') : $r('app.color.text_primary'))
                .onClick(() => {
                  this.switchExploreSource(s.id);
                })
            }, (s: BookSource) => s.id)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 8 })
      }

      if (this.categoriesLoading) {
        Row({ space: 8 }) {
          LoadingProgress().width(22).height(22)
          Text('正在加载发现分类…')
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .padding(20)
      } else if (this.categories.length === 0) {
        Text('暂无发现分类，请先在「书源管理」中启用带发现页的书源')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .padding(20)
      } else {
        Scroll() {
          Column({ space: 12 }) {
            ForEach(this.groups, (group: ExploreGroup) => {
              Column({ space: 6 }) {
                if (group.title.length > 0) {
                  Text(group.title)
                    .fontSize(14)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                }
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(group.items, (c: ExploreCategory) => {
                    Button(c.title)
                      .fontSize(12)
                      .height(30)
                      .padding({ left: 12, right: 12 })
                      .margin({ right: 8, bottom: 8 })
                      .backgroundColor($r('app.color.surface'))
                      .fontColor($r('app.color.text_primary'))
                      .onClick(() => {
                        this.openCategory(c);
                      })
                  }, (c: ExploreCategory) => c.id)
                }
                .width('100%')
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }, (group: ExploreGroup) => group.title + '_' + group.items.length)
          }
          .width('100%')
          .padding({ left: 20, right: 20, bottom: 24 })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  exploreListView(): void {
    Column() {
      Row({ space: 8 }) {
        Button('← 分类')
          .fontSize(12)
          .height(30)
          .padding({ left: 10, right: 10 })
          .backgroundColor($r('app.color.surface'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => {
            this.selectedUrl = '';
            this.selectedTitle = '';
            this.exploreResults = [];
            this.message = '';
          })
        Text(this.selectedTitle)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 20, right: 20, bottom: 8 })

      Scroll() {
        Column({ space: 10 }) {
          ForEach(this.exploreResults, (item: SearchResult) => {
            this.resultCard(item);
          }, (item: SearchResult, index: number) => item.sourceId + item.catalogUrl + index)

          if (this.exploreLoading) {
            Row({ space: 8 }) {
              LoadingProgress().width(20).height(20)
              Text('加载中…').fontSize(12).fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .justifyContent(FlexAlign.Center)
            .padding(12)
          } else {
            Button('加载下一页')
              .fontSize(12)
              .height(32)
              .backgroundColor($r('app.color.surface'))
              .fontColor($r('app.color.text_primary'))
              .onClick(() => {
                this.loadExplore(this.selectedUrl, this.explorePage + 1, true);
              })
          }
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 24 })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .layoutWeight(1)
  }

  build() {
    Column() {
      Row() {
        Text('发现')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Button(this.viewMode === 'manage' ? '返回' : '书源管理')
          .fontSize(13)
          .height(34)
          .padding({ left: 12, right: 12 })
          .backgroundColor($r('app.color.primary'))
          .onClick(() => {
            this.viewMode = this.viewMode === 'manage' ? 'explore' : 'manage';
            if (this.viewMode !== 'manage') {
              this.message = '';
              this.loadSources();
            }
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 12 })

      if (this.viewMode !== 'manage') {
        Row({ space: 8 }) {
          Button('发现页')
            .fontSize(13)
            .height(32)
            .padding({ left: 14, right: 14 })
            .backgroundColor(this.viewMode === 'explore' ? $r('app.color.primary') : $r('app.color.surface'))
            .fontColor(this.viewMode === 'explore' ? $r('app.color.on_primary') : $r('app.color.text_primary'))
            .onClick(() => {
              this.viewMode = 'explore';
              this.message = '';
            })
          Button('搜索')
            .fontSize(13)
            .height(32)
            .padding({ left: 14, right: 14 })
            .backgroundColor(this.viewMode === 'search' ? $r('app.color.primary') : $r('app.color.surface'))
            .fontColor(this.viewMode === 'search' ? $r('app.color.on_primary') : $r('app.color.text_primary'))
            .onClick(() => {
              this.viewMode = 'search';
              this.message = '';
            })
          Text(`${this.exploreSources.length} 个书源可发现`)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 8 })
      }

      if (this.viewMode !== 'manage' && this.message.length > 0) {
        Text(this.message)
          .fontSize(12)
          .fontColor($r('app.color.accent'))
          .alignSelf(ItemAlign.Start)
          .padding({ left: 20, right: 20, bottom: 8 })
      }

      if (this.viewMode === 'manage') {
        SourceManager()
          .layoutWeight(1)
      } else if (this.viewMode === 'search') {
        Row({ space: 8 }) {
          TextInput({ text: this.keyword, placeholder: '输入书名或作者' })
            .layoutWeight(1)
            .height(40)
            .fontSize(14)
            .backgroundColor($r('app.color.surface'))
            .onChange((value: string) => {
              this.keyword = value;
            })
          Button('搜索')
            .height(40)
            .fontSize(14)
            .backgroundColor($r('app.color.primary'))
            .enabled(!this.isSearching)
            .onClick(() => {
              this.doSearch();
            })
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 8 })

        Text(`已启用 ${this.enabledSources().length} 个书源`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .alignSelf(ItemAlign.Start)
          .padding({ left: 20, bottom: 8 })

        Scroll() {
          Column({ space: 10 }) {
            ForEach(this.results, (item: SearchResult) => {
              this.resultCard(item);
            }, (item: SearchResult, index: number) => item.sourceId + item.catalogUrl + index)
          }
          .padding({ left: 20, right: 20, bottom: 24 })
        }
        .width('100%')
        .layoutWeight(1)
      } else if (this.selectedUrl.length === 0) {
        this.categoryView();
      } else {
        this.exploreListView();
      }
    }
    .width('100%')
    .height('100%')
  }
}
