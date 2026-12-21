// Mobile settings use the same restrained shell in both presentations.
// Windows retains its embedded archive/classic layout.
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/app_build_info.dart';
import '../services/desktop_platform.dart' show isWindowsDesktop;
import '../widgets/app_ui/app_ui_scope.dart';
import '../widgets/home/home_design.dart';
import '../widgets/settings/classic_settings_icons.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'own_core_page.dart';

/// About page in the selected presentation: centered logo/name header, a short
/// intro paragraph, then the version and licence rows.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  static const versionText = AppBuildInfo.version;

  /// Pixel width of the bundled logo (assets/images/app_logo.webp). The logo
  /// is displayed at 80dp, so it only needs re-decoding above 4× DPI; clamping
  /// to the asset's real width keeps a high-DPI device from asking the decoder
  /// to upscale a surface the asset does not have. Keep it in sync with
  /// LOGO_SIZE in scripts/generate_app_icons.py.
  static const _logoPixelWidth = 384;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = HomePalette.of(context);
    final scheme = theme.colorScheme;
    final classic = AppUiScope.isClassic(context);
    final mobile = !isWindowsDesktop;

    final content = ListView(
      key: const ValueKey('about-scroll'),
      padding: mobile
          ? EdgeInsets.fromLTRB(
              16 + MediaQuery.paddingOf(context).left,
              12,
              16 + MediaQuery.paddingOf(context).right,
              24 + MediaQuery.paddingOf(context).bottom,
            )
          : featurePadding(context),
      children: [
        const _AboutLogo(),
        const SizedBox(height: 12),
        const _AboutHeading(),
        const SizedBox(height: 16),
        Text(
          '小宝噗由小宝科技打造，把小说、短剧、漫剧、漫画和听书聚到一起。'
          '所有签名与解密都在你的手机本地完成，不依赖第三方服务。',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: mobile ? palette.muted : scheme.onSurfaceVariant,
            height: 1.7,
          ),
        ),
        const SizedBox(height: 12),
        // The archive page labels its info panel; the pre-#291 page put the
        // grouped card straight under the intro paragraph.
        if (!mobile && !classic) ...[
          const SizedBox(height: 12),
          const SettingsSection(title: '应用信息', code: 'XBP / ABOUT'),
          const SizedBox(height: 14),
        ],
        const _AboutInfoCard(),
        const SizedBox(height: 16),
        Center(
          child: OutlinedButton.icon(
            key: const ValueKey('open-own-core-page'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const OwnCorePage()),
            ),
            icon: const Icon(LucideIcons.book_open, size: 18),
            label: const Text('小宝核心（自研本地书架）'),
          ),
        ),
        const SizedBox(height: 24),
        Center(
          child: Text(
            '© 2026 小宝科技 · 小宝噗\n请遵守相关法律法规',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: palette.muted, height: 1.5),
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
    if (mobile) {
      final page = SettingsPresentation(
        child: SettingsScaffold(
          title: '关于',
          showBack: Navigator.of(context).canPop(),
          body: content,
        ),
      );
      return classic ? page : WenkuScope(entrance: false, child: page);
    }
    return SettingsArchivePage(
      title: '关于',
      code: 'SYSTEM / ABOUT',
      child: content,
    );
  }

  /// 版本行点按：把版本号写进剪贴板，并用 SnackBar 明示已复制。
  static void _copyVersion(BuildContext context) {
    unawaited(Clipboard.setData(ClipboardData(text: AppBuildInfo.label)));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已复制版本号')));
  }
}

/// 信息卡：版本（点按复制）与开源许可。原作者的更新、源码、反馈与赞赏入口
/// 已随品牌替换移除；GPL-3.0 许可与第三方组件署名保留在许可页。
class _AboutInfoCard extends StatelessWidget {
  const _AboutInfoCard();

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    final scheme = Theme.of(context).colorScheme;
    final palette = HomePalette.of(context);
    final versionStyle = const TextStyle(fontSize: 13);
    final titleStyle = const TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w600,
    );
    final muted = classic ? palette.muted : scheme.onSurfaceVariant;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep the version inline while it and the row title fit; otherwise
        // move it to the subtitle so narrow or large-text layouts cannot
        // overflow the row.
        final mobile = !isWindowsDesktop;
        final chrome = mobile
            ? 16 + 16 + (classic ? 40 : 20) + 12 + 12 + 8 + 16
            : 16 + 16 + 21 + 12 + 8 + 8 + 14 + 6 + 15;
        final needed =
            chrome +
            _textWidth(context, '当前版本', titleStyle) +
            _textWidth(context, AppBuildInfo.label, versionStyle);
        final inline = constraints.maxWidth >= needed;
        final copyIcon = Icon(
          LucideIcons.copy,
          size: mobile ? 16 : 15,
          color: classic ? palette.muted : scheme.onSurfaceVariant,
        );
        final rows = <Widget>[
          _InfoRow(
            icon: LucideIcons.badge_check,
            title: '当前版本',
            subtitle: inline ? null : AppBuildInfo.label,
            trailing: inline
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        AppBuildInfo.label,
                        style: TextStyle(fontSize: 13, color: muted),
                      ),
                      SizedBox(width: mobile ? 8 : 6),
                      copyIcon,
                    ],
                  )
                : copyIcon,
            onTap: () => AboutPage._copyVersion(context),
          ),
          _InfoRow(
            icon: LucideIcons.scale,
            title: '开源许可',
            subtitle: 'GPL-3.0 与第三方组件许可',
            onTap: () => showLicensePage(
              context: context,
              applicationName: '小宝噗',
              applicationVersion: AboutPage.versionText,
              applicationLegalese:
                  '小宝噗由小宝科技基于 GPL-3.0 协议开源，第三方组件遵循其各自的许可协议。'
                  '原始开源项目的版权归其原作者所有；Wenku8 Flutter 界面来源与许可文本见 assets/licenses/wenku8。',
            ),
          ),
        ];
        if (classic) return SettingsGroupCard(children: rows);
        if (mobile) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var index = 0; index < rows.length; index++) ...[
                if (index > 0)
                  Divider(height: 0, thickness: 0, color: palette.line),
                rows[index],
              ],
            ],
          );
        }
        return ContentPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        );
      },
    );
  }

  static double _textWidth(BuildContext context, String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }
}

/// Information row: leading icon, title/subtitle and an optional trailing
/// value. The whole row is the tap target.
class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final classic = AppUiScope.isClassic(context);
    if (classic || !isWindowsDesktop) {
      return SettingsRow(
        icon: classicSettingsIcon(title, icon),
        iconTile: classic,
        title: title,
        subtitle: subtitle,
        trailing: trailing,
        onTap: onTap,
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        children: [
          ArchiveIcon(icon, size: 21),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppText(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 5),
                  AppText(
                    subtitle!,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          if (onTap != null) ...[
            const SizedBox(width: 8),
            const ArchiveIcon(CupertinoIcons.chevron_right, size: 14),
          ],
        ],
      ),
    );
    if (onTap == null) return content;
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: onTap,
        child: content,
      ),
    );
  }
}

/// 头部 logo：全幅图片，圆角与投影跟随图版的 15% 板式圆角。
class _AboutLogo extends StatelessWidget {
  const _AboutLogo();

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Center(
      // The bundled logo is full-bleed; 12 of 80 keeps the plate's 15%
      // corner radius so the image and the shadow outline agree.
      child: Container(
        key: const ValueKey('about-logo-plate'),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          // 墨水屏没有彩色投影可投；留一圈阴影只会糊成一团黑。
          boxShadow: !isWindowsDesktop || palette.eink
              ? null
              : [
                  BoxShadow(
                    color: palette.accentText.withValues(alpha: 0.20),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.asset(
            'assets/images/app_logo.webp',
            width: 80,
            height: 80,
            // Decode at the display size rather than the whole 384²
            // surface, which would hold ~590 KB in the image cache for a
            // 80dp logo.
            cacheWidth: (80 * MediaQuery.devicePixelRatioOf(context))
                .round()
                .clamp(80, AboutPage._logoPixelWidth),
            fit: BoxFit.contain,
            excludeFromSemantics: true,
          ),
        ),
      ),
    );
  }
}

/// 头部应用名与品牌副标题。
class _AboutHeading extends StatelessWidget {
  const _AboutHeading();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        AppText(
          '小宝噗',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            height: 1.25,
            fontWeight: FontWeight.bold,
            letterSpacing: -0.3,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 5),
        AppText(
          '小宝科技 · 小说 / 短剧 / 漫剧 / 漫画 / 听书',
          textAlign: TextAlign.center,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
        ),
      ],
    );
  }
}
