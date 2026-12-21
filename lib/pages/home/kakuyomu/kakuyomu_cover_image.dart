import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_cover_cache.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';

/// 站内相对地址补成绝对地址
///
/// 老赛事的海报是 `/images/contests/xxx/main.jpg` 这种形式，没有主机名，交给
/// 取图逻辑只会拿到一个取不到字节的地址，界面停在灰块加「点按重试」。
String kakuyomuCoverAbsoluteUrl(String url) {
  final String trimmed = url.trim();
  if (trimmed.isEmpty) return trimmed;
  if (trimmed.startsWith('//')) return 'https:$trimmed';
  if (trimmed.startsWith('/')) return 'https://kakuyomu.jp$trimmed';
  return trimmed;
}

/// 封面地址按站点给的原图取
///
/// 这里以前会把 kdkw 的 `cover_1000` 换成 `cover_500`、fotolife 的 jpg 再拼
/// 一个 `_120` 的缩略图先垫上去，省流量但画面上会先出一张糊图、等原图到了
/// 再盖一层。现在统一按原图取，慢网与并发交给字节缓存层限并发、带超时和重试
/// 顶住，出图就是一整张原图。
String kakuyomuCoverFullUrl(String url) => kakuyomuCoverAbsoluteUrl(url);

/// 书籍化封面
///
/// 站点两张 CDN 混着给：kdkw 的 cover_1000 webp 与 fotolife 的原图。地址丢给
/// Image.network 时没有超时与重试，慢网下不是一直空着就是挂死；这里按字节取
/// （限并发、单张超时、失败重试），拿到原图字节再解码，中间不拿缩略图顶替。
class KakuyomuCoverImage extends StatefulWidget {
  const KakuyomuCoverImage({
    required this.url,
    super.key,
  });

  /// 原图地址（站内相对地址会自动补全）
  final String url;

  @override
  State<KakuyomuCoverImage> createState() => _KakuyomuCoverImageState();
}

class _KakuyomuCoverImageState extends State<KakuyomuCoverImage> {
  Uint8List? _bytes;
  bool _failed = false;

  /// 地址换过之后，上一张图晚回来也不能盖掉新的
  int _token = 0;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(KakuyomuCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 滚动复用后地址变了，图和失败标记都得重来
    if (oldWidget.url != widget.url) {
      _bytes = null;
      _failed = false;
      _start();
    }
  }

  void _start() {
    final int token = ++_token;
    final Uint8List? cached = KakuyomuCoverCache.instance.peek(widget.url);
    if (cached != null) {
      _bytes = cached;
      _failed = false;
      return;
    }
    KakuyomuCoverCache.instance.load(widget.url).then((Uint8List? bytes) {
      if (!mounted || token != _token) return;
      setState(() {
        _bytes = bytes;
        _failed = bytes == null;
      });
    });
  }

  void _retry() {
    setState(() {
      _failed = false;
    });
    _start();
  }

  /// 解码宽度按格子实际物理像素给
  ///
  /// 以前各调用点写死 160/360/480 这类数值，格子铺得比这个大时原图就被解成
  /// 一张糊图再放大显示。按布局宽度乘设备像素比解，一张原图画面上就是一比一。
  int? _decodeWidth(BuildContext context, BoxConstraints constraints) {
    final double width = constraints.maxWidth;
    if (!width.isFinite || width <= 0) return null;
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final int pixels = (width * dpr).ceil();
    if (pixels <= 0) return null;
    // 上限挡住极端情况下的超大解码，正常格子远到不了
    return math.min(pixels, 2048);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    if (widget.url.isEmpty) {
      return Container(
        color: colorScheme.surfaceContainerHighest,
        alignment: Alignment.center,
        child: Icon(
          Icons.menu_book_outlined,
          color: colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Container(
      color: colorScheme.surfaceContainerHighest,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final Uint8List? bytes = _bytes;
          if (bytes == null) {
            if (_failed) {
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _retry,
                child: _buildRetry(colorScheme),
              );
            }
            return Center(
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            );
          }
          return Image.memory(
            bytes,
            fit: BoxFit.cover,
            cacheWidth: _decodeWidth(context, constraints),
            gaplessPlayback: true,
            // 缩小时默认的 low 采样会把原图糊成一团，中档采样画面才跟原图一致
            filterQuality: ui.FilterQuality.medium,
            errorBuilder:
                (BuildContext context, Object error, StackTrace? stack) =>
                    _buildRetry(colorScheme),
          );
        },
      ),
    );
  }

  Widget _buildRetry(ColorScheme colorScheme) {
    return Container(
      color: colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.refresh_rounded,
            size: 18,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 2),
          Text(
            '点按重试',
            style:
                context.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}