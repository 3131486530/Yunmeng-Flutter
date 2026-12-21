import 'package:material_ui/material_ui.dart';
import 'package:yunmeng/core/services/kakuyomu/kakuyomu_favorites.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/pages/home/kakuyomu/kakuyomu_work_page.dart';

/// 轻小说收藏夹
///
/// 只列本机收藏过的作品快照，不联网：喜欢的小说不用每次重新搜一遍。
/// 点条目进作品页，收藏时的标题、作者、更新时间都直接带过去，
/// 进页面第一眼就是中文标题。
class KakuyomuFavoritesPage extends StatefulWidget {
  const KakuyomuFavoritesPage({super.key});

  @override
  State<KakuyomuFavoritesPage> createState() => _KakuyomuFavoritesPageState();
}

class _KakuyomuFavoritesPageState extends State<KakuyomuFavoritesPage> {
  @override
  void initState() {
    super.initState();
    // 从别处直接打开这一页时也要能把本地收藏读出来，读完由监听刷新
    KakuyomuFavorites.instance.ensureLoaded();
  }

  @override
  Widget build(BuildContext context) {
    final KakuyomuFavorites favorites = KakuyomuFavorites.instance;
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的收藏'),
        actions: <Widget>[
          ListenableBuilder(
            listenable: favorites,
            builder: (BuildContext context, Widget? child) {
              if (favorites.count == 0) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Center(
                  child: Text(
                    '${favorites.count} 部',
                    style: context.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: favorites,
        builder: (BuildContext context, Widget? child) {
          if (!favorites.isLoaded) {
            return const Center(child: CircularProgressIndicator());
          }
          final List<KakuyomuFavorite> items = favorites.items;
          if (items.isEmpty) return _buildEmpty(context);
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
            itemCount: items.length,
            separatorBuilder: (BuildContext context, int index) =>
                const SizedBox(height: 8),
            itemBuilder: (BuildContext context, int index) =>
                _buildItem(context, items[index]),
          );
        },
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.star_border_rounded,
              size: 44,
              color: colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text(
              '还没有收藏的作品',
              style: context.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              '在作品页点右上角的星标即可收藏，之后在这里就能直接打开',
              textAlign: TextAlign.center,
              style: context.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildItem(BuildContext context, KakuyomuFavorite favorite) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final String subtitle = <String>[
      if (favorite.authorName.trim().isNotEmpty) favorite.authorName.trim(),
      if (favorite.updatedAt != null) '更新于 ${_formatDate(favorite.updatedAt!)}',
      '收藏于 ${_formatDate(favorite.savedAt)}',
    ].join(' · ');
    return Material(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openWork(context, favorite),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      favorite.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '取消收藏',
                icon: Icon(Icons.star_rounded, color: colorScheme.primary),
                onPressed: () => _remove(context, favorite),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openWork(BuildContext context, KakuyomuFavorite favorite) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => KakuyomuWorkPage(
          workId: favorite.workId,
          initialTitle: favorite.title,
          initialTranslatedTitle: favorite.displayTitle,
        ),
      ),
    );
  }

  Future<void> _remove(BuildContext context, KakuyomuFavorite favorite) async {
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    await KakuyomuFavorites.instance.remove(favorite.workId);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('已取消收藏《${favorite.displayTitle}》'),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  String _formatDate(DateTime time) {
    final DateTime local = time.toLocal();
    final String month = local.month.toString().padLeft(2, '0');
    final String day = local.day.toString().padLeft(2, '0');
    return '${local.year}-$month-$day';
  }
}