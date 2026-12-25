import { uiMaterial } from '@kit.ArkUI';
import { BookshelfPage } from './BookshelfPage';
import { ExplorePage } from './ExplorePage';
import { SettingsPage } from './SettingsPage';

@Entry
@Component
struct Index {
  @State currentIndex: number = 0;
  @StorageProp('statusBarVp') statusBarVp: number = 0;
  @StorageProp('navIndicatorVp') navIndicatorVp: number = 0;
  // 全局夜间主题：底栏图标切到浅色版本，保证深色玻璃上清晰可见
  @StorageProp('appNight') appNight: boolean = false;

  @Builder
  tabItem(index: number, icon: Resource, iconDark: Resource): void {
    Column({ space: 4 }) {
      Image(this.appNight ? iconDark : icon)
        .width(24)
        .height(24)
        .objectFit(ImageFit.Contain)
        .opacity(this.currentIndex === index ? 1 : 0.6)
      Row()
        .width(this.currentIndex === index ? 22 : 0)
        .height(2)
        .borderRadius(1)
        .backgroundColor($r('sys.color.brand'))
    }
    .width('100%')
    .height(50)
    .justifyContent(FlexAlign.Center)
  }

  build() {
    Column() {
      Tabs({ barPosition: BarPosition.End, index: this.currentIndex }) {
        TabContent() {
          Column() {
            BookshelfPage()
          }
          .width('100%')
          .height('100%')
          .padding({ top: this.statusBarVp, bottom: 50 + this.navIndicatorVp + 16 })
        }.tabBar(this.tabItem(0, $r('app.media.ic_tab_bookshelf'), $r('app.media.ic_tab_bookshelf_dark')))

        TabContent() {
          Column() {
            ExplorePage()
          }
          .width('100%')
          .height('100%')
          .padding({ top: this.statusBarVp, bottom: 50 + this.navIndicatorVp + 16 })
        }.tabBar(this.tabItem(1, $r('app.media.ic_tab_explore'), $r('app.media.ic_tab_explore_dark')))

        TabContent() {
          Column() {
            SettingsPage()
          }
          .width('100%')
          .height('100%')
          .padding({ top: this.statusBarVp, bottom: 50 + this.navIndicatorVp + 16 })
        }.tabBar(this.tabItem(2, $r('app.media.ic_tab_settings'), $r('app.media.ic_tab_settings_dark')))
      }
      .width('100%')
      .layoutWeight(1)
      .barHeight(50)
      .barOverlap(true)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .barFloatingStyle({
        adaptToHandedness: true,
        barBottomMargin: this.navIndicatorVp,
        maskHeight: 0,
        systemMaterial: new uiMaterial.ImmersiveMaterial({
          style: uiMaterial.ImmersiveStyle.THIN,
          colorInvert: true,
          interactive: true,
          lightEffect: {}
        })
      })
      .onChange((index: number) => {
        this.currentIndex = index;
      })
    }
    .width('100%')
    .height('100%')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .backgroundColor($r('app.color.main_bg'))
  }
}
