import 'dart:math';

import 'package:yunmeng/core/models/name_gen/name_dictionary.dart';
import 'package:yunmeng/core/models/name_gen/name_gen_options.dart';

/// 名字生成器
///
/// 纯函数式的名字生成逻辑，根据词典与参数组合出人名、地名或其他名字。
/// 人名与地名由词典的 [NameDictionary.isCharBased] 声明生成方式：
/// 逐字式按字数组合多个单字，整词式直接取一个完整词条；
/// 其他类别按用户定义的一组词组池依次取词拼接。
class NameGenerator {
  NameGenerator._();

  /// 生成单个名字
  ///
  /// 根据词典类别自动分派到对应的生成逻辑，返回 null 表示词典数据不足。
  static String? generate(
    NameDictionary dictionary, {
    required NameGenOptions options,
    required Random random,
  }) {
    // 词条列表词典：每条词条就是一个完整结果，直接整条抽取
    if (dictionary.isEntryList) {
      return _pickOne(dictionary.entries, random);
    }
    switch (dictionary.category) {
      case NameCategory.person:
        return generatePerson(dictionary, options: options, random: random);
      case NameCategory.place:
        return generatePlace(dictionary, options: options, random: random);
      case NameCategory.other:
        return generateOther(dictionary, random: random);
    }
  }

  /// 从词条列表随机抽取若干不重复词条
  ///
  /// 词条数不足 [count] 时按实际词条数返回，不做任何拼接组合。
  /// 词典声明了 [NameDictionary.prefixLength] 或 [NameDictionary.suffixLength]
  /// 时，先随机抽取一个词条的前缀/后缀，再把抽中词条的原前缀/后缀替换成该
  /// 片段；片段字数超过词条本身长度时保持原样。两者互斥，以前缀优先。
  static List<String> pickEntries(
    NameDictionary dictionary, {
    required int count,
    required Random random,
  }) {
    final entries = dictionary.entries.where((e) => e.trim().isNotEmpty).toList();
    if (entries.isEmpty) return const [];

    final List<String> picked;
    if (entries.length <= count) {
      picked = List<String>.of(entries)..shuffle(random);
    } else {
      picked = <String>[];
      final pool = List<String>.of(entries);
      for (int i = 0; i < count && pool.isNotEmpty; i++) {
        picked.add(pool.removeAt(random.nextInt(pool.length)));
      }
    }

    final int prefixLength = dictionary.prefixLength;
    final int suffixLength = dictionary.suffixLength;
    if (prefixLength <= 0 && suffixLength <= 0) return picked;
    return [
      for (final entry in picked)
        suffixLength > 0
            ? _replaceSuffix(entry, entries, suffixLength, random)
            : _replacePrefix(entry, entries, prefixLength, random),
    ];
  }

  /// 用随机词条的前缀替换 [entry] 的原前缀
  ///
  /// 新前缀取自随机词条的前 [length] 个字；词条本身不足 [length] 个字，
  /// 或随机到的词条字数不足时，保持原词条不变。
  static String _replacePrefix(
    String entry,
    List<String> sourcePool,
    int length,
    Random random,
  ) {
    final List<int> target = entry.runes.toList();
    final String sourceEntry = sourcePool[random.nextInt(sourcePool.length)];
    final List<int> source = sourceEntry.runes.toList();
    if (target.length <= length || source.length < length) return entry;
    return String.fromCharCodes(<int>[
      ...source.take(length),
      ...target.skip(length),
    ]);
  }

  /// 用随机词条的后缀替换 [entry] 的原后缀
  ///
  /// 新后缀取自随机词条的末 [length] 个字；词条本身不足 [length] 个字，
  /// 或随机到的词条字数不足时，保持原词条不变。
  static String _replaceSuffix(
    String entry,
    List<String> sourcePool,
    int length,
    Random random,
  ) {
    final List<int> target = entry.runes.toList();
    final String sourceEntry = sourcePool[random.nextInt(sourcePool.length)];
    final List<int> source = sourceEntry.runes.toList();
    if (target.length <= length || source.length < length) return entry;
    return String.fromCharCodes(<int>[
      ...target.take(target.length - length),
      ...source.skip(source.length - length),
    ]);
  }

  /// 批量生成名字
  ///
  /// 生成 [count] 个名字并对同批次结果去重；当词典无法继续生成时提前结束。
  static List<String> generateBatch(
    NameDictionary dictionary, {
    required NameGenOptions options,
    required int count,
    required Random random,
  }) {
    final results = <String>[];
    final seen = <String>{};
    // 去重会消耗循环配额：词池较小时前 count 次抽样可能大量落在重复项上，
    // 明明还能生成新名字却只返回两三成，用户看到的条数与设定不符。
    // 这里改为按「尝试次数上限 + 结果数达标」双条件循环：
    // 结果凑够即停；词池为空等必然失败的情况仍由 name == null 立即退出，不会空转。
    final int maxAttempts = count * 4;
    for (int attempt = 0; attempt < maxAttempts && results.length < count; attempt++) {
      final name = generate(dictionary, options: options, random: random);
      if (name == null) break;
      if (seen.add(name)) results.add(name);
    }
    return results;
  }

  /// 生成人名
  ///
  /// 姓氏优先取自定义姓氏，否则从词典姓氏池随机选取；
  /// 名字部分按性别从对应用字池组合，最后依据 [NameDictionary.givenFirst]
  /// 决定"姓+名"还是"名+姓"的拼接顺序。
  static String? generatePerson(
    NameDictionary dictionary, {
    required NameGenOptions options,
    required Random random,
  }) {
    final customSurname = options.customSurname.trim();
    final surname = customSurname.isNotEmpty
        ? customSurname
        : _pickOne(dictionary.pool(NamePoolKeys.surname), random);
    if (surname == null) return null;

    final given = _buildGivenName(dictionary, options.gender, options.givenLength, random);
    if (given == null || given.isEmpty) return null;

    return dictionary.givenFirst ? '$given$surname' : '$surname$given';
  }

  /// 生成地名
  ///
  /// 按词典声明的生成方式组合主体词：逐字式由单字按字数组合，整词式取一个
  /// 完整地名；后缀优先取自定义后缀，否则从词典后缀池随机选取。
  static String? generatePlace(
    NameDictionary dictionary, {
    required NameGenOptions options,
    required Random random,
  }) {
    final stemPool = dictionary.pool(NamePoolKeys.stem);
    if (stemPool.isEmpty) return null;

    final String? stem = dictionary.isCharBased
        ? _pickChars(stemPool, _resolveLength(options.stemLength, random), random)
        : _pickOne(stemPool, random);
    if (stem == null || stem.isEmpty) return null;

    final customSuffix = options.customSuffix.trim();
    final suffix = customSuffix.isNotEmpty
        ? customSuffix
        : (_pickOne(dictionary.pool(NamePoolKeys.suffix), random) ?? '');
    return '$stem$suffix';
  }

  /// 生成其他类别的名字
  ///
  /// 按词典中各组词池的顺序，依次从每个词组池随机取一个词条并拼接；
  /// 任一词组池没有词条时无法组合出完整名字，返回 null。
  static String? generateOther(
    NameDictionary dictionary, {
    required Random random,
  }) {
    final keys = dictionary.partKeys;
    if (keys.isEmpty) return null;

    final buffer = StringBuffer();
    for (final key in keys) {
      final part = _pickOne(dictionary.pool(key), random);
      if (part == null) return null;
      buffer.write(part);
    }
    return buffer.toString();
  }

  /// 构建名字部分
  ///
  /// 按性别取向选择用字池：指定性别时优先取该性别池，池为空时回退到另一性别；
  /// 不限性别时合并两性用字池。逐字式按字数组合单字，整词式直接取一个完整词条。
  static String? _buildGivenName(
    NameDictionary dictionary,
    PersonGender gender,
    int length,
    Random random,
  ) {
    final malePool = dictionary.pool(NamePoolKeys.male);
    final femalePool = dictionary.pool(NamePoolKeys.female);

    final List<String> pool;
    switch (gender) {
      case PersonGender.male:
        pool = malePool.isNotEmpty ? malePool : femalePool;
        break;
      case PersonGender.female:
        pool = femalePool.isNotEmpty ? femalePool : malePool;
        break;
      case PersonGender.random:
        pool = [...malePool, ...femalePool];
        break;
    }
    if (pool.isEmpty) return null;

    if (dictionary.isCharBased) {
      return _pickChars(pool, _resolveLength(length, random), random);
    }
    return _pickOne(pool, random);
  }

  /// 解析字数：大于 0 时使用指定值，否则随机取 1~2
  static int _resolveLength(int length, Random random) {
    return length > 0 ? length : 1 + random.nextInt(2);
  }

  /// 从词条池随机选取一个词条，池为空时返回 null
  static String? _pickOne(List<String> pool, Random random) {
    if (pool.isEmpty) return null;
    return pool[random.nextInt(pool.length)];
  }

  /// 从逐字池随机组合 [length] 个字（不重复），池不足时取池内全部
  static String _pickChars(List<String> pool, int length, Random random) {
    if (pool.isEmpty || length <= 0) return '';
    final count = length.clamp(1, pool.length);
    final remaining = List<String>.from(pool);
    final buffer = StringBuffer();
    for (int i = 0; i < count; i++) {
      buffer.write(remaining.removeAt(random.nextInt(remaining.length)));
    }
    return buffer.toString();
  }
}
