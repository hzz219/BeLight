import 'package:flutter_test/flutter_test.dart';
import 'package:pure_deficit/services/food_search_service.dart';

void main() {
  final score = FoodSearchService.scoreMatch;

  test('搜鸡蛋时优先展示蛋类主体，复合菜和甜点排在后面', () {
    final hits = FoodSearchService('鸡蛋').rank([
      '蛋糕',
      '番茄鸡蛋饭',
      '水煮蛋',
      '豆浆',
      '鸡蛋白',
      '茶叶蛋',
      '蛋挞',
      '鸡蛋',
    ], namesOf: (name) => [name]);
    expect(hits, ['鸡蛋', '鸡蛋白', '水煮蛋', '茶叶蛋', '番茄鸡蛋饭', '蛋糕', '蛋挞']);
  });

  test('别名双向命中，支持菜名内的别名和搜索词内的核心词', () {
    for (final (query, name) in [
      ('西红柿', '番茄'),
      ('地瓜', '红薯'),
      ('鸡肉', '鸡胸肉'),
      ('全蛋', '荷包蛋'),
      ('红薯', '紫薯'),
      ('绿叶菜', '时蔬'),
      ('白饭', '糙米饭'),
      ('瘦牛肉', '酱牛肉'),
      ('全麦吐司', '面包'),
      ('美式', '拿铁'),
      ('牛奶', '脱脂奶'),
      ('豆浆', '无糖豆浆'),
      ('甜玉米', '糯玉米'),
      ('老酸奶', '低糖酸奶'),
      ('基围虾', '虾仁'),
      ('巴沙鱼', '龙利鱼'),
      ('隆江猪脚饭', '猪脚饭'),
    ]) {
      expect(score(name, query), greaterThanOrEqualTo(80), reason: query);
      expect(score(query, name), greaterThanOrEqualTo(80), reason: name);
    }
    expect(score('番茄炒蛋', '西红柿'), greaterThan(55));
    expect(score('蒸红薯', '地瓜'), greaterThan(55));
    expect(score('番茄', '凉拌西红柿'), greaterThanOrEqualTo(80));
  });

  test('清洗空白和大小写，多关键词须全部命中', () {
    expect(score('  MILK  ', ' milk '), score('milk', 'milk'));
    expect(score('Milk Tea', ' MILK   tea '), greaterThanOrEqualTo(100));
    expect(score('鸡胸肉', '鸡 胸'), greaterThan(0));
    expect(score('红烧牛肉拉面', '牛肉 面'), greaterThan(0));
    expect(score('番茄牛肉面', '牛肉 西红柿'), greaterThan(0));
    expect(score('酱牛肉', '牛肉 面'), 0);
  });

  test('保留顺序子序列；交集至少一半，排除无意义量词', () {
    expect(score('清蒸鱼', '清鱼'), greaterThanOrEqualTo(55));
    expect(score('清蒸鲈鱼', '清鲈'), 55 + 2);
    expect(score('丁甲丙', '甲乙丙丁'), 30 + 3);
    expect(score('豆腐', '红豆'), 25 + 4);
    expect(score('豆腐', '红豆沙'), 0);
    expect(score('100克', '米克'), 0);
    expect(score('一份', '个份'), 0);
    for (final query in [' ', '的', '个', '份', '克', 'ml', 'g']) {
      expect(score('100ml · 1份 · 50g', query, useCount: 100), 0);
    }
  });

  test('频次加权有上限，仅加权命中项，短名称优先，同分保持原序', () {
    final base = score('水煮蛋', '鸡蛋');
    expect(score('水煮蛋', '鸡蛋', useCount: 3), base + 6);
    expect(score('水煮蛋', '鸡蛋', useCount: 100), base + 15);
    expect(score('米饭', '鸡蛋', useCount: 100), 0);
    expect(score('卤蛋', '鸡蛋'), greaterThan(base));
    expect(
      FoodSearchService('鸡蛋').rank(
        ['水煮蛋', '茶叶蛋', '白煮蛋'],
        namesOf: (name) => [name],
        useCountOf: (name) => name == '白煮蛋' ? 1 : 0,
      ),
      ['白煮蛋', '水煮蛋', '茶叶蛋'],
    );
  });
}
