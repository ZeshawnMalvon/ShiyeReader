import { uiMaterial } from '@kit.ArkUI';
import { BookshelfPage } from './BookshelfPage';
import { ExplorePage } from './ExplorePage';
import { SettingsPage } from './SettingsPage';

@Entry
@Component
struct Index {
  @State currentIndex: number = 0;

  @Builder
  tabItem(index: number, label: string): void {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(15)
        .fontWeight(this.currentIndex === index ? FontWeight.Bold : FontWeight.Normal)
        // 使用系统颜色资源，配合 THIN 材质 + colorInvert 实现自动反色
        .fontColor(this.currentIndex === index ? $r('sys.color.brand') : $r('sys.color.font_primary'))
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
          .padding({ bottom: 104 })
        }.tabBar(this.tabItem(0, '书架'))

        TabContent() {
          Column() {
            ExplorePage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: 104 })
        }.tabBar(this.tabItem(1, '发现'))

        TabContent() {
          Column() {
            SettingsPage()
          }
          .width('100%')
          .height('100%')
          .padding({ bottom: 104 })
        }.tabBar(this.tabItem(2, '设置'))
      }
      .width('100%')
      .layoutWeight(1)
      .barOverlap(true)
      .barFloatingStyle({
        adaptToHandedness: true,
        barBottomMargin: 16,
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
    .backgroundColor($r('app.color.main_bg'))
  }
}
