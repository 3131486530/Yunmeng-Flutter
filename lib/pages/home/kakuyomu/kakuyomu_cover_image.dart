import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_cover_cache.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/theme/qw_theme_extension.dart';

/// 封面统一降到站点 CDN 的 500 宽规格
///
/// 站点默认给 cover_1000，一张十几万字节；一屏要铺十几张，手机上凑齐很慢，
/// 没到的那几张就一直空着。500 宽解码出来跟格子宽度差不多，体积只剩三分之
/// 一，跟列表和详情页的小图都够用。
String kakuyomuCoverThumbUrl(String url) {
  final String absolute = kakuyomuCoverAbsoluteUrl(url);
  if (absolute.isEmpty) return absolute;
  return absolute.replaceFirst('/cover_1000/', '/cover_500/');
}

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

/// fotolife 缩略图：`xxx.jpg` 换成 `xxx_120.jpg`
///
/// 那批原图常有 1MB 以上，缩略只有 jpg 有（png 一律 403），所以只给 jpg
/// 生成，其余返回空串由调用方跳过。站内 `/images/...` 的图没有缩略规格，
/// 也返回空串。
String kakuyomuCoverLowResUrl(String url) {
  final String absolute = kakuyomuCoverAbsoluteUrl(url);
  if (!absolute.contains('cdn-ak.f.st-hatena.com')) return '';
  final int query = absolute.indexOf('?');
  final String path = query < 0 ? absolute : absolute.substring(0, query);
  if (!path.toLowerCase().endsWith('.jpg')) return '';
  return path.substring(0, path.length - 4) + '_120.jpg';
}

/// 书籍化封面
///
/// 站点两张 CDN 混着给：kdkw 的 500 宽 webp 五十来 KB，fotolife 的原图常有上
/// 兆。地址直接丢给 Image.network 时，慢网下不是一直空着就是挂死；这里改成
/// 先按字节取（带超时、限并发、失败重试），拿到再解码，几 KB 的缩略图先顶
/// 上去，主图到了盖上去，彻底失败才给点按重试的入口。
class KakuyomuCoverImage extends StatefulWidget {
  const KakuyomuCoverImage({
    required this.url,
    required this.decodeWidth,
    super.key,
  });

  /// 主图地址（已换成 500 宽规格）
  final String url;

  /// 解码宽度，按格子实际像素给，省内存
  final int decodeWidth;

  @override
  State<KakuyomuCoverImage> createState() => _KakuyomuCoverImageState();
}

class _KakuyomuCoverImageState extends State<KakuyomuCoverImage> {
  Uint8List? _main;
  Uint8List? _low;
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
      _main = null;
      _low = null;
      _failed = false;
      _start();
    }
  }

  void _start() {
    final int token = ++_token;
    final KakuyomuCoverCache cache = KakuyomuCoverCache.instance;
    final Uint8List? cached = cache.peek(widget.url);
    if (cached != null) {
      _main = cached;
      return;
    }
    _loadLow(token);
    cache.load(widget.url).then((Uint8List? bytes) {
      if (!mounted || token != _token) return;
      setState(() {
        _main = bytes;
        _failed = bytes == null;
      });
    });
  }

  void _loadLow(int token) {
    final String lowUrl = kakuyomuCoverLowResUrl(widget.url);
    if (lowUrl.isEmpty) return;
    KakuyomuCoverCache.instance.load(lowUrl).then((Uint8List? bytes) {
      if (!mounted || token != _token || bytes == null) return;
      setState(() => _low = bytes);
    });
  }

  void _retry() {
    setState(() {
      _failed = false;
    });
    _start();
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
          color: context.iconTintOr(colorScheme.onSurfaceVariant),
        ),
      );
    }
    // 低清在下、主图在上：主图到的时候只是多盖一层，不会把已经出图的那层
    // 换掉重建，也就不会闪一下
    final Widget layers = Stack(
      fit: StackFit.expand,
      children: <Widget>[
        if (_low != null)
          Image.memory(
            _low!,
            fit: BoxFit.cover,
            cacheWidth: widget.decodeWidth,
            gaplessPlayback: true,
            errorBuilder:
                (BuildContext context, Object error, StackTrace? stack) =>
                    const SizedBox.shrink(),
          ),
        if (_main != null)
          Image.memory(
            _main!,
            fit: BoxFit.cover,
            cacheWidth: widget.decodeWidth,
            gaplessPlayback: true,
            errorBuilder:
                (BuildContext context, Object error, StackTrace? stack) =>
                    const SizedBox.shrink(),
          ),
        // 连低清都没有才铺提示，有画面就别拿提示盖上去
        if (_failed && _main == null && _low == null) _buildRetry(colorScheme),
      ],
    );
    return Container(
      color: colorScheme.surfaceContainerHighest,
      // 失败之后整块都能点，有低清顶着的时候也一样
      child: _failed && _main == null
          ? GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _retry,
              child: layers,
            )
          : layers,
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
            color: context.iconTintOr(colorScheme.onSurfaceVariant),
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