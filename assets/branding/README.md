# 小宝噗品牌素材

本目录保存 **小宝噗（小宝科技）** 的品牌源文件：

- `app_icon_source.png`：2048×2048 图标母版（白色页边 + 15% 圆角底板），各平台图标由它生成。
- `brand_lockup.png`：1600×560 横版品牌图，README 顶图使用。
- `xiaobaopu_logo.svg`：矢量版 Logo，Linux 桌面图标使用同一份（`packaging/arch/com.fqapp.fqapp.svg`）。

## 品牌规范

| 项目 | 内容 |
| --- | --- |
| 应用名 | 小宝噗 |
| 品牌 / 出品方 | 小宝科技 |
| 口号 | 让阅读和追剧，简单一点 |
| 主色渐变 | `#FFB84D` → `#FF8257` → `#FF5E7A` |
| 形象 | 冒着热气的小笼包「小宝」 |

## 重新生成

修改母版后，在项目根目录执行（需要 Pillow >= 9.1 与 numpy）：

```sh
python scripts/generate_xiaobaopu_brand.py   # 重画母版、品牌图与 SVG
python scripts/generate_app_icons.py         # Android 图标、Windows ico、应用内 logo
python scripts/generate_ios_app_icon.py      # iOS 1024 图标
python scripts/generate_macos_app_icons.py   # macOS 图标组
```

`scripts/generate_xiaobaopu_brand.py` 中的 `STOPS`、`INK` 与 `_mascot_layers()` 可调整配色和小宝的表情；母版由脚本重画，不要直接手改 PNG，否则下次运行脚本会覆盖。生成结果随源码保存，正常构建无需 Python、Pillow 或 numpy。

Android 的 archive / study / minimal 桌面图标与 iOS 的备选图标组复用默认图标；切换主题桌面图标时都会显示小宝噗图标。
