import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:file_picker/file_picker.dart';
import 'package:yunmeng/core/models/book.dart';
import 'package:yunmeng/core/utils/soft_keyboard.dart';
import 'package:yunmeng/core/utils/typography_extension.dart';
import 'package:yunmeng/core/providers/riverpod/bookshelf_controller.dart';
import 'package:yunmeng/core/services/app_paths.dart';
import 'package:yunmeng/core/services/workspace/book_folder_service.dart';
import 'package:yunmeng/shared/widgets/widgets.dart';
import 'package:yunmeng/shared/widgets/qw_text_field.dart';

/// 移动端简介输入框的固定高度
///
/// 竖向排列下输入框不再随剩余空间伸展，改用固定高度保证多行输入有足够的可视区域
const double _mobileSynopsisHeight = 120;

/// 显示新建作品弹窗
///
/// [groupId] 新建作品归属的分组 UUID，空字符串表示"书架（未分组）"；
/// 由当前书架所处的分组传入，保证新建的书留在用户点击创建的那个分组里
Future<void> showNewBookDialog(BuildContext context, {String groupId = ''}) {
  return showDialogBase(
    context: context,
    title: '新建作品',
    width: 560,
    height: 360,
    // 内容竖向排列、高度随内容变化，需启用自适应高度
    adaptiveHeight: true,
    content: _NewBookDialogContent(groupId: groupId),
  );
}

/// 显示修改作品信息弹窗
Future<void> showEditBookDialog(BuildContext context, BookModel book) {
  return showDialogBase(
    context: context,
    title: '修改信息',
    width: 560,
    height: 360,
    // 内容竖向排列、高度随内容变化，需启用自适应高度
    adaptiveHeight: true,
    content: _NewBookDialogContent(book: book),
  );
}

/// 新建/编辑作品对话框内容
class _NewBookDialogContent extends ConsumerStatefulWidget {
  /// 编辑模式时传入的作品数据
  final BookModel? book;

  /// 新建模式下的归属分组 UUID（空字符串表示未分组）
  final String groupId;

  const _NewBookDialogContent({this.book, this.groupId = ''});

  @override
  ConsumerState<_NewBookDialogContent> createState() => _NewBookDialogContentState();
}

class _NewBookDialogContentState extends ConsumerState<_NewBookDialogContent> {
  // 书名控制器
  late final TextEditingController _titleController;
  // 简介控制器
  late final TextEditingController _synopsisController;
  // 书名焦点节点
  final _titleFocusNode = FocusNode();
  // 简介焦点节点
  final _synopsisFocusNode = FocusNode();
  // 选中的封面路径（新建时为文件选择器返回的图片路径，编辑时为作品目录下已有封面的路径）
  String? _coverPath;
  // 错误信息
  String? _errorMessage;
  // 是否正在加载
  bool _isLoading = false;
  // 是否为编辑模式
  bool get _isEditMode => widget.book != null;
  // 原始封面文件名（编辑模式下用于判断是否更换了封面）
  String _originalCoverFileName = '';
  // 是否重新选择了封面
  bool _coverReplaced = false;

  @override
  void initState() {
    super.initState();
    // 编辑模式：预填充数据
    if (_isEditMode) {
      _titleController = TextEditingController(text: widget.book!.title);
      _synopsisController = TextEditingController(text: widget.book!.synopsis);
      _originalCoverFileName = widget.book!.coverFileName;
      _coverPath = _originalCoverFileName.isEmpty
          ? null
          : BookFolderService().coverFilePath(widget.book!);
    } else {
      _titleController = TextEditingController();
      _synopsisController = TextEditingController();
    }
  }

  @override
  void dispose() {
    _titleController.dispose();
    _synopsisController.dispose();
    _titleFocusNode.dispose();
    _synopsisFocusNode.dispose();
    super.dispose();
  }

  /// 选择封面图片
  Future<void> _pickCoverImage() async {
    try {
      final result = await FilePicker.pickFile(
        type: FileType.image,
      );

      // 选择器可能返回空列表，取 single 会抛 StateError，这里显式判空
      final pickedPath =
          result?.path;
      if (pickedPath != null && mounted) {
        setState(() {
          _coverPath = pickedPath;
          _coverReplaced = true;
        });
      }
    } catch (e) {
      // 选择图片失败：提示用户，避免点了没反应
      if (mounted) {
        SnackBarService.show(context, '选择封面失败，请重试');
      }
    }
  }

  /// 本次创建流程是否真的新建了作品目录
  ///
  /// 书名重复时目录可能本来就属于另一本同名作品，失败清理只能删自己新建的那份，
  /// 否则会把已存在作品的章节、设定、封面一并删掉
  bool _createdNewDirectory = false;

  /// 创建作品目录结构
  Future<String> _createBookDirectory(String bookTitle) async {
    final worksPath = await AppPaths.instance.getBooksPath();
    final bookFolderPath = '$worksPath${Platform.pathSeparator}$bookTitle';

    final bookDirectory = Directory(bookFolderPath);
    _createdNewDirectory = false;
    if (!bookDirectory.existsSync()) {
      bookDirectory.createSync(recursive: true);
      // 创建 chapters 文件夹用于存放章节文件
      Directory('$bookFolderPath${Platform.pathSeparator}chapters').createSync();
      _createdNewDirectory = true;
    }

    return bookFolderPath;
  }

  /// 复制封面到作品目录
  /// 
  /// 将选中的封面图片复制到作品目录下，命名为 cover.扩展名（保留原格式）。
  /// 数据库只记录封面文件名，完整路径由 AppPaths 按作品目录拼接
  Future<String?> _copyCoverToBookDirectory(String bookFolderPath) async {
    if (_coverPath == null || _coverPath!.isEmpty) {
      return null;
    }

    try {
      final sourceFile = File(_coverPath!);
      if (!sourceFile.existsSync()) {
        return null;
      }

      // 获取原文件扩展名，保留原格式
      final extension = _coverPath!.split('.').last.toLowerCase();
      final coverExtension = ['.jpg', '.jpeg', '.png', '.gif', '.webp'].contains('.$extension') 
          ? '.$extension' 
          : '.png';
      
      // 封面命名为 cover.扩展名
      final coverFileName = 'cover$coverExtension';
      await sourceFile.copy('$bookFolderPath${Platform.pathSeparator}$coverFileName');
      return coverFileName;
    } catch (e) {
      // 复制失败，返回 null
      return null;
    }
  }

  /// 删除作品目录下指定的封面文件
  /// 
  /// [coverFileName] 为空表示原本没有封面，无需删除
  void _deleteCoverFile(String bookFolderPath, String coverFileName) {
    if (coverFileName.isEmpty) {
      return;
    }

    final coverFile = File('$bookFolderPath${Platform.pathSeparator}$coverFileName');
    if (coverFile.existsSync()) {
      coverFile.deleteSync();
    }
  }

  /// 校验书名能否用作作品目录名，返回错误提示，合法时返回 null
  ///
  /// 书名会被直接当成作品目录名：章节、设定、封面都存在该目录下，
  /// 书架的删除、移入回收站、云同步也都按这个目录名定位整本书。
  /// 一旦书名里带上路径分隔符，目录就会变成多级路径，甚至与另一本书的
  /// 目录嵌套在一起，删除或移动其中一本时会连带搬走别的作品；只由点组成
  /// 的书名则会指向当前目录或上级目录。这类名字必须在入口就拦下。
  String? _validateTitle(String title) {
    if (title.isEmpty) return '请输入书名';
    if (title.contains('/') || title.contains('\\')) {
      return '书名不能包含 / 或 \\';
    }
    if (title == '.' || title == '..') {
      return '书名不能为 . 或 ..';
    }
    // 控制字符会在路径拼接与日志里造成异常显示
    if (RegExp(r'[\x00-\x1F]').hasMatch(title)) {
      return '书名包含不可见字符，请重新输入';
    }
    // 书名会直接当成作品目录名：中文按 3 字节估算，超过 200 字节就顶到主流
    // 文件系统 255 字节的上限，建目录与改名都会失败，用户只看到「创建失败，
    // 请重试」，长书名（粘贴整段文字）等于永远建不了书。上限与导出侧
    // 文件名 60 字符的截断保持一致
    if (title.runes.length > 60) {
      return '书名不能超过 60 个字';
    }
    return null;
  }

  /// 处理创建作品
  Future<void> _handleCreate() async {
    final title = _titleController.text.trim();

    // 书名必填与合法性校验
    final titleError = _validateTitle(title);
    if (titleError != null) {
      setState(() => _errorMessage = titleError);
      return;
    }

    // 校验通过后先收起输入法：弹窗关闭时键盘才不会「弹出又收起」
    await dismissSoftKeyboard();
    if (!mounted) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    // 在 async gap 之前获取 Provider 引用
    final bookshelfController = ref.read(bookshelfProvider.notifier);
    final synopsis = _synopsisController.text.trim();

    // 书名重复预检：作品目录以书名为名，重名时后续会复用已存在作品的目录，
    // 若等到 addBook 返回重名再清理，就会把那本作品的文件一起删掉
    if (bookshelfController.books.any((book) => book.title == title)) {
      setState(() {
        _errorMessage = '书名已存在';
        _isLoading = false;
      });
      return;
    }

    try {
      // 1. 创建作品目录结构
      final bookFolderPath = await _createBookDirectory(title);

      // 2. 复制封面到作品目录（如果有选择封面）
      final coverFileName = await _copyCoverToBookDirectory(bookFolderPath);

      // 3. 调用 Provider 创建作品（只操作数据库）
      final result = await bookshelfController.addBook(
        bookTitle: title,
        coverFileName: coverFileName ?? '',
        synopsis: synopsis,
        groupId: widget.groupId,
      );

      if (mounted) {
        if (result == 1) {
          // 书名已存在：只删本次新建的目录
          // 目录原本就存在时它属于另一本同名作品，绝不能递归删除
          if (_createdNewDirectory) {
            try {
              Directory(bookFolderPath).deleteSync(recursive: true);
            } catch (e) {
              debugPrint('清理临时作品目录失败: $e');
            }
          }
          setState(() {
            _errorMessage = '书名已存在';
            _isLoading = false;
          });
        } else {
          // 创建成功，关闭弹窗并显示提示
          Navigator.of(context).pop();
          SnackBarService.show(context, '作品创建成功');
        }
      }
    } catch (e, stackTrace) {
      // 诊断用：把真实异常与堆栈打到日志，并在弹窗里显示具体原因，
      // 避免只看到「创建失败，请重试」而无法定位建目录/写库的根因
      debugPrint('新建作品失败: $e');
      debugPrint(stackTrace.toString());
      if (mounted) {
        final detail = e.toString();
        setState(() {
          _errorMessage = detail.length > 200
              ? '创建失败：${detail.substring(0, 200)}…'
              : '创建失败：$detail';
          _isLoading = false;
        });
      }
    }
  }

  /// 处理更新作品信息
  Future<void> _handleUpdate() async {
    final title = _titleController.text.trim();

    // 书名必填与合法性校验
    // 改名会触发作品目录重命名，含路径分隔符的书名会把目录搬到别的位置
    final titleError = _validateTitle(title);
    if (titleError != null) {
      setState(() => _errorMessage = titleError);
      return;
    }

    // 校验通过后先收起输入法：弹窗关闭时键盘才不会「弹出又收起」
    await dismissSoftKeyboard();
    if (!mounted) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    // 在 async gap 之前获取 Provider 引用
    final bookshelfController = ref.read(bookshelfProvider.notifier);
    final synopsis = _synopsisController.text.trim();
    final oldTitle = widget.book!.title;
    final worksPath = await AppPaths.instance.getBooksPath();

    // 目录改名后若写库失败，必须把目录改回去，否则记录里的书名与磁盘目录对不上，
    // 后续读写章节都会按新书名去找一个不存在的目录，整本书看起来像是丢了
    String? renamedFromPath;
    String? renamedToPath;

    try {
      // 保存后的作品目录（书名变化时文件夹会先重命名到该目录）
      final bookFolderPath = '$worksPath${Platform.pathSeparator}$title';
      final titleChanged = title != oldTitle;

      // 书名唯一性：重名会让两本作品指向同一个目录，
      // 之后删除或移动其中一本会连带破坏另一本的章节文件
      if (titleChanged &&
          bookshelfController.books.any(
              (book) => book.uuid != widget.book!.uuid && book.title == title)) {
        setState(() {
          _errorMessage = '书名已存在';
          _isLoading = false;
        });
        return;
      }

      // 1. 如果书名变化，先重命名文件夹（作品目录下的封面等文件随之移动）
      if (titleChanged) {
        final oldPath = '$worksPath${Platform.pathSeparator}$oldTitle';
        final newPath = bookFolderPath;

        final oldDir = Directory(oldPath);
        if (oldDir.existsSync()) {
          // 检查新路径是否已存在
          final newDir = Directory(newPath);
          if (newDir.existsSync()) {
            if (mounted) {
              setState(() {
                _errorMessage = '书名已存在';
                _isLoading = false;
              });
            }
            return;
          }
          // 重命名文件夹
          await oldDir.rename(newPath);
          renamedFromPath = oldPath;
          renamedToPath = newPath;
        }
      }

      // 2. 处理封面变化
      // 封面被清空：未重新选择封面且原本有封面
      final bool coverCleared =
          !_coverReplaced && _coverPath == null && _originalCoverFileName.isNotEmpty;

      // 更换封面时先复制新封面，成功后再删旧文件；否则复制失败会让封面直接丢失
      String finalCoverFileName = _originalCoverFileName;
      if (_coverReplaced) {
        final newCoverFileName =
            await _copyCoverToBookDirectory(bookFolderPath);
        if (newCoverFileName != null) {
          // 新旧文件名相同说明新封面已就地覆盖旧文件，此时再删会把新封面删掉
          if (newCoverFileName != _originalCoverFileName) {
            _deleteCoverFile(bookFolderPath, _originalCoverFileName);
          }
          finalCoverFileName = newCoverFileName;
        }
      } else if (coverCleared) {
        _deleteCoverFile(bookFolderPath, _originalCoverFileName);
        finalCoverFileName = '';
      }

      // 3. 更新数据库
      await bookshelfController.updateBookInfo(
        bookUuid: widget.book!.uuid,
        title: title,
        synopsis: synopsis,
        coverFileName: finalCoverFileName,
      );

      if (mounted) {
        // 先弹提示再关闭弹窗：关闭后本页 context 已失效，取 Overlay 会异常
        SnackBarService.show(context, '修改成功');
        Navigator.of(context).pop();
      }
    } catch (e) {
      debugPrint('更新作品信息失败: $e');
      // 目录已改名但写库失败时回滚目录名，保持记录与磁盘一致
      await _rollbackFolderRename(renamedFromPath, renamedToPath);
      if (mounted) {
        setState(() {
          _errorMessage = '修改失败，请重试';
          _isLoading = false;
        });
      }
    }
  }

  /// 写库失败时把已改名的作品目录改回原书名
  Future<void> _rollbackFolderRename(String? fromPath, String? toPath) async {
    if (fromPath == null || toPath == null) return;
    try {
      final toDir = Directory(toPath);
      // 目标目录不存在说明改名本就没落地，无需处理
      if (!toDir.existsSync()) return;
      // 原路径已被别的目录占用时不强行覆盖
      if (Directory(fromPath).existsSync()) return;
      await toDir.rename(fromPath);
    } catch (e) {
      debugPrint('回滚作品目录名失败: $fromPath <- $toPath，$e');
    }
  }

  /// 处理提交（根据模式调用不同方法）
  Future<void> _handleSubmit() async {
    if (_isEditMode) {
      await _handleUpdate();
    } else {
      await _handleCreate();
    }
  }

  /// 取消并关闭弹窗
  Future<void> _handleCancel() async {
    // 关闭前先收起输入法，避免弹窗关闭时键盘先弹出再收起
    await dismissSoftKeyboard();
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.all(20),
      // 测量内容区的实际可用宽度，供封面按比例推导尺寸
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double availableWidth = constraints.maxWidth;

          // 移动端：居中封面、书名、简介自上而下竖向排列
          {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 封面（水平居中）
                _buildCoverSection(colorScheme, availableWidth),
                const SizedBox(height: 16),
                // 书名（必填）
                _buildTitleField(colorScheme),
                const SizedBox(height: 16),
                // 简介（非必填，多行）
                SizedBox(
                  height: _mobileSynopsisHeight,
                  child: _buildSynopsisField(),
                ),
                const SizedBox(height: 20),
                // 底部按钮区域
                _buildButtonRow(),
              ],
            );
          }

        },
      ),
    );
  }

  /// 构建封面选择区域
  ///
  /// 移动端：封面等比缩小到与书架页封面相当的大小，水平居中，去掉按钮，改由点击封面本身选择封面
  Widget _buildCoverSection(ColorScheme colorScheme, double availableWidth) {
    // 移动端：封面宽度取内容区可用宽度的三分之一，
    // 与书架页每行三列时单本书的封面视觉大小相当
    {
      final double coverWidth = availableWidth / 3;

      // 竖向排列下封面单独占一行，水平居中显示
      return Center(
        // 点击封面即可选择封面图片
        child: GestureDetector(
          onTap: _pickCoverImage,
          child: Container(
            // 宽高比 3:4，与书架页封面保持一致
            width: coverWidth,
            height: coverWidth * 4 / 3,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: colorScheme.outline.withValues(alpha: 0.3),
              ),
            ),
            // 根据是否选择了封面显示不同内容
            child: _buildCoverImage(colorScheme),
          ),
        ),
      );
    }

  }

  /// 构建封面图片
  Widget _buildCoverImage(ColorScheme colorScheme) {
    if (_coverPath == null || _coverPath!.isEmpty) {
      // 移动端没有独立的选择按钮，用文字提示引导用户点击封面选择图片
      return _buildCoverPlaceholder(
        colorScheme,
        icon: Icons.image_outlined,
        hint: '点击选择封面',
      );
    }

    // 判断是本地文件还是网络图片
    final file = File(_coverPath!);
    return ClipRRect(
      borderRadius: BorderRadius.circular(7),
      child: file.existsSync()
          ? Image.file(
              file,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stackTrace) {
                // 图片加载失败时显示占位图标
                return _buildCoverPlaceholder(colorScheme, icon: Icons.broken_image_outlined);
              },
            )
          : _buildCoverPlaceholder(colorScheme, icon: Icons.broken_image_outlined),
    );
  }

  /// 构建封面占位内容
  ///
  /// 未选择封面或图片加载失败时显示图标；移动端封面较小，图标等比缩小，
  /// 并可在图标下方附带一段提示文字
  Widget _buildCoverPlaceholder(
    ColorScheme colorScheme, {
    required IconData icon,
    String? hint,
  }) {
    final double iconSize = 32;
    final Color placeholderColor = colorScheme.onSurface.withValues(alpha: 0.3);

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: iconSize, color: placeholderColor),
          if (hint != null) ...[
            const SizedBox(height: 8),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: context.bodySmall?.copyWith(color: placeholderColor),
            ),
          ],
        ],
      ),
    );
  }

  /// 构建书名输入框（必填）
  Widget _buildTitleField(ColorScheme colorScheme) {
    return QwTextField(
        controller: _titleController,
        focusNode: _titleFocusNode,
        autofocus: true,
        decoration: InputDecoration(
          labelText: '书名',
          hintText: '请输入书名',
          errorText: _errorMessage,
          suffix: Text(
            '*',
            style: context.titleLarge?.copyWith(color: colorScheme.error),
          ),
        ),
        onChanged: (_) {
          // 输入时清除错误信息
          if (_errorMessage != null) {
            setState(() => _errorMessage = null);
          }
        },
        onSubmitted: (_) => _handleSubmit(),
      );
  }

  /// 构建简介输入框（非必填，多行）
  Widget _buildSynopsisField() {
    return QwTextField(
        controller: _synopsisController,
        focusNode: _synopsisFocusNode,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        decoration: const InputDecoration(
          labelText: '简介',
          hintText: '请输入作品简介（选填）',
          alignLabelWithHint: true,
        ),
      );
  }

  /// 构建底部按钮行
  Widget _buildButtonRow() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        // 取消按钮
        SizedBox(
          width: 80,
          height: 36,
          child: TextButton(
            onPressed: _isLoading ? null : _handleCancel,
            child: const Text('取消'),
          ),
        ),
        const SizedBox(width: 12),
        // 创建/保存按钮
        SizedBox(
          width: 80,
          height: 36,
          child: FilledButton(
            onPressed: _isLoading ? null : _handleSubmit,
            child: _isLoading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(_isEditMode ? '保存' : '创建'),
          ),
        ),
      ],
    );
  }
}
