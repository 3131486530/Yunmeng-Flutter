/// 文本解析工具类
/// 
/// 用于解析导入的文本内容，识别章节和分卷结构
class TextParser {
  /// 中文数字到阿拉伯数字的映射
  static const Map<String, int> _chineseNumberMap = {
    '零': 0, '〇': 0,
    '一': 1, '二': 2, '三': 3, '四': 4,
    '五': 5, '六': 6, '七': 7, '八': 8, '九': 9,
    '十': 10, '百': 100, '千': 1000, '万': 10000, '亿': 100000000,
  };

  /// 分卷识别正则表达式
  /// 匹配格式：
  /// - 第X卷、第X部、卷X、部X
  /// - X可以是阿拉伯数字或中文数字
  static final RegExp _volumePattern = RegExp(
    r'^[\s]*(第\s*([零〇一二三四五六七八九十百千万亿\d]+)\s*(卷|部)|卷\s*([零〇一二三四五六七八九十百千万亿\d]+)|部\s*([零〇一二三四五六七八九十百千万亿\d]+))[\s:：]*(.*)$',
    multiLine: true,
  );

  /// 章节识别正则表达式
  /// 匹配格式：
  /// - 第X章、第X节、Chapter X
  /// - 纯数字开头：1、章节名、001 章节名、1. 章节名
  /// - X可以是阿拉伯数字或中文数字
  static final RegExp _chapterPattern = RegExp(
    r'^[\s]*(第\s*([零〇一二三四五六七八九十百千万亿\d]+)\s*(章|节)|Chapter\s*(\d+)|^(\d+)[\s.、．]+(.*)$)',
    multiLine: true,
  );

  /// 处理分卷标题行，命中返回 true
  bool _applyVolumeLine(_ParseState state, String line) {
    final volumeMatch = _volumePattern.firstMatch(line);
    if (volumeMatch == null) return false;
    // 正文里的「第二部分……」「第三部门……」不能当卷标题，否则其间正文会丢
    if (!_looksLikeVolumeLine(line)) return false;

    // 保存上一个章节
    state.flush();

    // 提取分卷信息
    state.currentVolume = _extractVolumeTitle(volumeMatch);
    if (state.currentVolume.isNotEmpty) {
      state.volumes.add(state.currentVolume);
    }

    // 重置章节相关状态
    state.currentChapter = null;
    state.currentContent = null;
    state.volumeOrderIndex = 0;
    // 切换分卷时清空章节标题集合，因为不同分卷的章节标题可以相同
    state.chapterTitleSet.clear();
    return true;
  }

  /// 处理章节标题行，命中返回 true
  bool _applyChapterLine(_ParseState state, String line) {
    final chapterMatch = _chapterPattern.firstMatch(line);
    final numericMatch = chapterMatch != null
        ? null
        : _numericChapterPattern.firstMatch(line);
    if (chapterMatch == null && numericMatch == null) return false;
    // 长且带句读标点的行、以及「第三节车厢」这类正文行不是章节标题
    if (!_looksLikeChapterLine(line)) return false;

    // 「1、章节名」这类纯数字标题与正文里的「3 个月后，他终于……」
    // 在正则层面无法区分，只有短且不带句读标点的行才按标题处理，
    // 否则正文会被拦腰切成多章
    final bool isPureNumericHeader = numericMatch != null ||
        (chapterMatch != null &&
            chapterMatch.group(3) == null &&
            chapterMatch.group(4) == null);
    if (isPureNumericHeader && !_looksLikeNumericChapterLine(line)) {
      return false;
    }

    // 提取章节信息
    final chapterInfo = chapterMatch != null
        ? _extractChapterInfo(chapterMatch, line)
        : _extractNumericChapterInfo(numericMatch!);

    // 生成唯一标识（分卷名|章节标题）
    final chapterKey = '${state.currentVolume}|${chapterInfo.title}';

    // 重复的章节标题跳过，后续内容追加到当前章节
    if (state.chapterTitleSet.contains(chapterKey)) return true;

    // 保存上一个章节
    state.flush();

    state.chapterTitleSet.add(chapterKey);
    state.globalOrderIndex++;
    state.volumeOrderIndex++;
    state.currentChapter = ParsedChapter(
      title: chapterInfo.title,
      volumeName: state.currentVolume,
      orderIndex: state.globalOrderIndex,
      volumeOrderIndex: state.volumeOrderIndex,
      chapterNumber: chapterInfo.number,
    );
    state.currentContent = StringBuffer();
    // 卷标题之后、本章标题之前的孤行文本前置到章首，避免整段丢失
    state.takePendingInto(state.currentContent!);
    return true;
  }

  /// 句读标点（不含顿号：顿号是「1、章节名」这类编号的常用分隔符）
  static final RegExp _sentencePunctuation = RegExp(r'[。！？；，,;!?]');

  /// 「节」后直接接这些字时是正文词（节车厢/节日/节目/节课……），不是章节标题
  static final RegExp _chapterBodyWordPattern =
      RegExp(r'^(车|日|目|课|气|能|点|制|奏|拍|班|假|约|俭|省)');

  /// 章节标题行的经验特征
  ///
  /// 「第X节」同样允许直接跟任意文字，「第三节车厢里」「第三节日……」会被
  /// 当成章节标题，把正文截成大量碎章。标题行不带句读标点、「节」后不接
  /// 上述正文词。
  bool _looksLikeChapterLine(String line) {
    if (line.length > 40 && _sentencePunctuation.hasMatch(line)) return false;
    final Match? afterJie = RegExp(
      r'^[\s]*第\s*[零〇一二三四五六七八九十百千万亿\d]+\s*节',
    ).firstMatch(line);
    if (afterJie != null) {
      final String rawRest = line.substring(afterJie.end);
      final bool hasSeparator = RegExp(r'^[：:\s]').hasMatch(rawRest);
      final String rest = rawRest.trimLeft();
      // 「第三节 车厢里的对话」带分隔符仍是标题；
      // 「第三节车厢里，他坐下」紧跟文体词，是正文
      if (!hasSeparator && rest.isNotEmpty &&
          _chapterBodyWordPattern.hasMatch(rest)) {
        return false;
      }
    }
    return true;
  }

  /// 「部」「卷」后直接接这些字时是正文词（部分/部门/部位……），不是分卷标题
  static final RegExp _volumeBodyWordPattern =
      RegExp(r'^(分|门|位|件|队|长|落|署|员|下|里|中|外|内|上|前|后)');

  /// 分卷标题行的经验特征
  ///
  /// 卷正则里「第X部/第X卷」之后允许直接跟任意文字，正文中的
  /// 「第二部分是关键」「第三部门负责……」会被整行吃掉当成卷标题。一旦误判为
  /// 分卷，卷标题与下一个章节标题之间的正文就失去归属，只能被丢弃。
  /// 真正的标题行则偏短、不带句读标点、「部」后不接「部分/部门」这类正文词，
  /// 据此把正文留在正文里。
  bool _looksLikeVolumeLine(String line) {
    if (line.length > 30) return false;
    if (_sentencePunctuation.hasMatch(line)) return false;
    final Match? afterBu =
        RegExp(r'^[\s]*第\s*[零〇一二三四五六七八九十百千万亿\d]+\s*部').firstMatch(line);
    if (afterBu != null) {
      final String rawRest = line.substring(afterBu.end);
      // 带空格/冒号的是「第X部 卷名」的标题写法，直接认；
      // 紧跟汉字时只有短标题（「第一部风起」）才认，文体词一律算正文
      final bool hasSeparator = RegExp(r'^[：:\s]').hasMatch(rawRest);
      final String rest = rawRest.trimLeft();
      if (!hasSeparator && rest.isNotEmpty) {
        if (_volumeBodyWordPattern.hasMatch(rest)) return false;
        if (rest.length > 8) return false;
      }
    }
    return true;
  }

  /// 数字后紧跟量词时更像正文（「2024 年 3 月 5 日」「3 个月后」「5 年后」）
  static final RegExp _numericUnitPattern = RegExp(
    r'^\s*\d{1,5}\s*(年|月|日|号|时|分|秒|点|岁|天|周|个|次|人|元|块|米|公里|%|％)',
  );

  /// 纯数字开头的行是否更像章节标题
  ///
  /// 标题的经验特征：偏短、不带句读标点、数字后不接量词。
  /// 据此把「3 个月后，……」「2024 年 3 月 5 日」这类正文留在正文里。
  bool _looksLikeNumericChapterLine(String line) {
    if (line.length > 40) return false;
    if (_numericUnitPattern.hasMatch(line)) return false;
    return !_sentencePunctuation.hasMatch(line);
  }

  /// 未识别到任何章节时，将整篇文本作为第一章
  ParsedChapter _fallbackChapter(String content) {
    return ParsedChapter(
      title: '第一章',
      volumeName: '',
      orderIndex: 1,
      volumeOrderIndex: 1,
      chapterNumber: 1,
      content: content.trim(),
    );
  }

  /// 纯数字章节识别（如 "1、章节名" 或 "001 章节名"）
  static final RegExp _numericChapterPattern = RegExp(
    r'^[\s]*(\d{1,5})[\s.、．]+(.+)$',
    multiLine: true,
  );

  /// 解析文本内容，提取章节和分卷信息
  /// 
  /// [content] 原始文本内容
  /// 返回解析结果，包含分卷列表和章节列表
  ParseResult parse(String content) {
    // 解析入口再兜一层 BOM：调用方可能绕过导入服务直接把文件内容传进来，
    // 首字符是 U+FEFF 时「第一章」这类标题行匹配不上，整章会被并入前文
    if (content.startsWith('\uFEFF')) {
      content = content.substring(1);
    }
    final lines = content.split('\n');
    final state = _ParseState();

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      // 跳过空行（但如果是章节内容的一部分则保留）
      if (line.isEmpty) {
        state.appendBlank();
        continue;
      }
      // 分卷标题行
      if (_applyVolumeLine(state, line)) continue;
      // 章节标题行
      if (_applyChapterLine(state, line)) continue;
      // 普通文本行，添加到当前章节内容
      state.appendText(line);
    }

    // 保存最后一个章节
    state.flush();
    // 末尾仍未归属的孤行文本回挂到最后一章，不能随解析结束一起丢掉
    state.appendPendingToLastChapter();

    // 如果没有识别到任何章节，将整个文本作为第一章
    final chapters = state.chapters.isEmpty && content.trim().isNotEmpty
        ? <ParsedChapter>[_fallbackChapter(content)]
        : state.chapters;

    return ParseResult(
      volumes: state.volumes.toList(),
      chapters: chapters,
    );
  }

  /// 提取分卷标题
  String _extractVolumeTitle(Match match) {
    // 尝试从不同分组提取数字
    String? numberStr;
    String suffix = '';
    
    if (match.group(2) != null) {
      // 格式：第X卷/部
      numberStr = match.group(2);
      suffix = match.group(3) ?? '卷';
    } else if (match.group(4) != null) {
      // 格式：卷X
      numberStr = match.group(4);
      suffix = '卷';
    } else if (match.group(5) != null) {
      // 格式：部X
      numberStr = match.group(5);
      suffix = '部';
    }
    
    if (numberStr == null) return '';
    
    // 保留原始数字字符串（用于显示，如 "001" 或 "一九五"）
    final originalNumStr = numberStr.trim();
    // 提取附加的标题（如 "第一卷 天地玄黄" 中的 "天地玄黄"）
    final extraTitle = match.group(6)?.trim() ?? '';
    
    // 保留原始数字格式（阿拉伯数字保留前导零，中文数字保留原样）
    final displayNum = originalNumStr;
    
    if (extraTitle.isNotEmpty) {
      return '第$displayNum$suffix $extraTitle';
    }
    return '第$displayNum$suffix';
  }

  /// 从正则匹配中提取章节信息
  _ChapterInfo _extractChapterInfo(Match match, String originalLine) {
    String? numberStr;
    String suffix = '章';
    
    if (match.group(2) != null) {
      // 格式：第X章/节
      numberStr = match.group(2);
      suffix = match.group(3) ?? '章';
    } else if (match.group(4) != null) {
      // 格式：Chapter X
      numberStr = match.group(4);
      suffix = '章';
    }
    
    final number = numberStr != null ? _convertToNumber(numberStr) : 0;
    // 保留原始数字字符串（用于显示，如 "001" 或 "一九五"）
    final originalNumStr = numberStr?.trim() ?? '';
    // 判断原始数字是否为阿拉伯数字格式
    final isArabicNumber = originalNumStr.isNotEmpty && RegExp(r'^\d+$').hasMatch(originalNumStr);
    
    // 提取章节名（标题行中除去章节编号的部分）
    String title = originalLine;
    // 尝试提取章节名部分
    final afterNumber = RegExp(r'(?:第\s*[零〇一二三四五六七八九十百千万亿\d]+\s*[章节]|Chapter\s*\d+)[\s:：]*(.*)$')
        .firstMatch(originalLine);
    if (afterNumber != null && afterNumber.group(1) != null) {
      final name = afterNumber.group(1)!.trim();
      if (name.isNotEmpty) {
        if (isArabicNumber) {
          title = '第$originalNumStr$suffix $name';
        } else {
          // 中文数字保留原始格式
          title = '第$originalNumStr$suffix $name';
        }
      } else {
        if (isArabicNumber) {
          title = '第$originalNumStr$suffix';
        } else {
          title = '第$originalNumStr$suffix';
        }
      }
    } else {
      if (isArabicNumber) {
        title = '第$originalNumStr$suffix';
      } else {
        title = '第$originalNumStr$suffix';
      }
    }
    
    return _ChapterInfo(number: number, title: title, originalNumberStr: originalNumStr);
  }

  /// 从纯数字格式中提取章节信息
  _ChapterInfo _extractNumericChapterInfo(Match match) {
    final numberStr = match.group(1) ?? '1';
    final name = match.group(2)?.trim() ?? '';
    final number = int.tryParse(numberStr) ?? 1;
    
    String title;
    if (name.isNotEmpty) {
      // 保留原始数字字符串（包括前导零）
      title = '第$numberStr章 $name';
    } else {
      title = '第$numberStr章';
    }
    
    return _ChapterInfo(number: number, title: title, originalNumberStr: numberStr);
  }

  /// 将中文数字或阿拉伯数字字符串转换为整数
  int _convertToNumber(String str) {
    str = str.trim();
    
    // 如果是纯阿拉伯数字，直接转换
    if (RegExp(r'^\d+$').hasMatch(str)) {
      return int.tryParse(str) ?? 0;
    }
    
    // 判断是否为中文逐位制格式（仅包含数字字符，不包含位置制单位）
    // 逐位制示例：一九五 → 195, 二零二六 → 2026, 一二 → 12
    if (_isDigitByDigitChinese(str)) {
      return _convertDigitByDigitChinese(str);
    }
    
    // 中文位置制数字转换
    // 处理规则：
    // - "十" = 10, "十一" = 11, "十九" = 19
    // - "二十" = 20, "二十一" = 21
    // - "一百二十三" = 123
    // - "一万零一" = 10001
    // - "一亿二千三百万" = 123000000
    int result = 0;
    int current = 0;
    bool afterZero = false;

    for (int i = 0; i < str.length; i++) {
      final char = str[i];
      final value = _chineseNumberMap[char];

      if (value == null) continue;

      if (value >= 10) {
        // 位置制单位：十、百、千、万、亿
        if (value >= 10000) {
          // 万、亿：将已累积的值乘以单位
          result = (result + current) * value;
          current = 0;
        } else {
          // 十、百、千：将当前数字乘以单位并累加
          if (current == 0 && !afterZero) current = 1;
          result += current * value;
          current = 0;
        }
        afterZero = false;
      } else {
        // 数字：0-9
        if (value == 0) {
          result += current;
          current = 0;
          afterZero = true;
        } else {
          current = value;
          afterZero = false;
        }
      }
    }

    result += current;

    return result > 0 ? result : 0;
  }

  /// 判断字符串是否为中文逐位制格式
  ///
  /// 逐位制格式仅包含数字字符（零一二三四五六七八九〇），
  /// 不包含位置制单位（十百千万亿等）
  static bool _isDigitByDigitChinese(String str) {
    if (str.isEmpty) return false;
    final digitChars = {'零', '一', '二', '三', '四', '五', '六', '七', '八', '九', '〇'};
    for (int i = 0; i < str.length; i++) {
      if (!digitChars.contains(str[i])) return false;
    }
    return true;
  }

  /// 将中文逐位制数字字符串转换为整数
  ///
  /// 每个字符代表一位数字，按位拼接
  /// 例如：一九五 → 195, 二零二六 → 2026, 一二 → 12
  static int _convertDigitByDigitChinese(String str) {
    final digitMap = <String, int>{
      '零': 0, '〇': 0,
      '一': 1, '二': 2, '三': 3, '四': 4,
      '五': 5, '六': 6, '七': 7, '八': 8, '九': 9,
    };
    int result = 0;
    for (int i = 0; i < str.length; i++) {
      final digit = digitMap[str[i]];
      if (digit == null) return 0;
      result = result * 10 + digit;
    }
    return result;
  }
}

/// 解析结果
class ParseResult {
  /// 所有分卷名列表
  final List<String> volumes;
  
  /// 所有章节列表
  final List<ParsedChapter> chapters;
  
  ParseResult({
    required this.volumes,
    required this.chapters,
  });
}

/// 解析出的章节数据
class ParsedChapter {
  /// 章节标题
  final String title;
  
  /// 所属分卷名（空字符串表示未分卷）
  final String volumeName;
  
  /// 全局排序索引
  final int orderIndex;
  
  /// 卷内排序索引
  final int volumeOrderIndex;
  
  /// 章节序号
  final int chapterNumber;
  
  /// 章节内容
  String content;
  
  ParsedChapter({
    required this.title,
    required this.volumeName,
    required this.orderIndex,
    required this.volumeOrderIndex,
    required this.chapterNumber,
    this.content = '',
  });
}

/// 章节信息内部类
class _ChapterInfo {
  final int number;
  final String title;
  final String originalNumberStr; // 保留原始数字字符串（包括前导零）
  
  _ChapterInfo({required this.number, required this.title, this.originalNumberStr = ''});
}


/// 文本解析过程中的可变状态，集中承载游标与缓存，避免拆分后方法间传递大量参数
class _ParseState {
  final List<ParsedChapter> chapters = <ParsedChapter>[];
  final Set<String> volumes = <String>{}; // 收集所有分卷名

  /// 用于检测重复章节标题的集合（格式：分卷名|章节标题）
  final Set<String> chapterTitleSet = <String>{};

  String currentVolume = ''; // 当前分卷名
  int globalOrderIndex = 0; // 全局章节序号
  int volumeOrderIndex = 0; // 卷内章节序号
  StringBuffer? currentContent; // 当前章节内容缓存
  ParsedChapter? currentChapter; // 当前正在处理的章节

  /// 尚未归属任何章节的文本行（卷首语，或分卷标题误判后被切出来的正文）
  final List<String> pendingLines = <String>[];

  /// 空行：若正在收集章节内容则保留一个换行
  void appendBlank() {
    final content = currentContent;
    if (content != null) {
      content.writeln();
      return;
    }
    if (pendingLines.isNotEmpty) {
      pendingLines.add('');
    }
  }

  /// 普通文本行追加到当前章节内容
  void appendText(String line) {
    final content = currentContent;
    if (content != null) {
      content.writeln(line);
      return;
    }
    // 分卷标题之后、首个章节标题之前的文字此前直接丢弃：卷首语整段消失，
    // 分卷标题被误判时损失的是正文本体。先暂存，等下一章创建时前置到章首。
    pendingLines.add(line);
  }

  /// 把暂存的孤行文本写到新章节开头
  void takePendingInto(StringBuffer buffer) {
    if (pendingLines.isEmpty) return;
    for (final String line in pendingLines) {
      buffer.writeln(line);
    }
    pendingLines.clear();
  }

  /// 全书结束时仍未归属的文本回挂到最后一章末尾
  void appendPendingToLastChapter() {
    if (pendingLines.isEmpty || chapters.isEmpty) return;
    final ParsedChapter last = chapters.last;
    final StringBuffer buffer = StringBuffer(last.content);
    if (buffer.isNotEmpty) buffer.writeln();
    for (final String line in pendingLines) {
      buffer.writeln(line);
    }
    last.content = buffer.toString().trim();
    pendingLines.clear();
  }

  /// 落盘当前正在收集的章节
  void flush() {
    final chapter = currentChapter;
    final content = currentContent;
    if (chapter != null && content != null) {
      chapter.content = content.toString().trim();
      chapters.add(chapter);
    }
  }
}
