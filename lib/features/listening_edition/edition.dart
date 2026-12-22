import 'package:flutter/foundation.dart' show kIsWeb;

Uri mediaUri(String revision, String file) {
  if (revision.isEmpty) return Uri.base.resolve('edition/$file');
  final name = 'edition/$revision/$file';
  return kIsWeb
      ? Uri.base.resolve(name)
      : Uri.parse('asset:///assets/newsroom/$name');
}

typedef Line = ({String english, String chinese, String phrase, String note});
typedef Question = ({int cue, List<String> options, int answer, String reason});

class Story {
  const Story(
    this.id,
    this.title,
    this.subtitle,
    this.category,
    this.level,
    this.teaser,
    this.lines,
    this.quiz, {
    this.cueKeys,
    this.revision = '',
    this.cloudMaterialId,
  });
  final List<String>? cueKeys;
  final String revision;
  final String? cloudMaterialId;
  final int id;
  final String title, subtitle, category, level, teaser;
  final List<Line> lines;
  final Question quiz;
  String get key => 'story-$id';
  String get image => Uri.base.resolve('edition/$id.jpg').toString();
  Clip clip(int index) => Clip(this, index);
}

class Clip {
  const Clip(this.story, this.index);
  final Story story;
  final int index;
  Line get line => story.lines[index];
  String get key => '${story.key}-${story.cueKeys?[index] ?? index}';
  Uri get uri => mediaUri(story.revision, '${story.id}-$index.wav');
}

final allClips = [
  for (final story in stories)
    for (int i = 0; i < story.lines.length; i++) story.clip(i),
];

const stories = [
  Story(
    0,
    'A Lake Before Breakfast',
    '早餐前，去湖邊走走',
    '旅行',
    'A2',
    '小鎮還沒醒，麵包店的燈已經亮了。跟著麵包師的手指，看看湖面上發生了什麼。',
    [
      (
        english: 'I woke up before the rest of the town.',
        chinese: '整座小鎮還沒醒來，我就醒了。',
        phrase: 'the rest of',
        note: '指「其餘的」。這裡用 town 代指鎮上的人。',
      ),
      (
        english: 'On the way to the lake, I passed a tiny bakery.',
        chinese: '去湖邊的路上，我經過一家小麵包店。',
        phrase: 'On the way to',
        note: '在去某地的路上。換成「回家的路上」就說 on the way home。',
      ),
      (
        english: 'The baker handed me a warm roll and pointed to the water.',
        chinese: '麵包師遞給我一個熱麵包，指了指湖面。',
        phrase: 'handed me',
        note: 'hand 當動詞是「遞給」。試著說 Could you hand me my bag?',
      ),
      (
        english: 'For a moment, the mountains had two peaks each.',
        chinese: '有那麼一瞬間，每座山都長出了兩個山頭。',
        phrase: 'For a moment',
        note: '形容短暫的一刻。也可以說 Wait for a moment.',
      ),
      (
        english: 'Then a duck swam through the second one.',
        chinese: '接著，一隻鴨子游過了水裡的那一個。',
        phrase: 'the second one',
        note: 'one 指前面提到的山頭。第二個山頭原來是倒影。',
      ),
    ],
    (
      cue: 2,
      options: ['held', 'handed', 'handled'],
      answer: 1,
      reason: 'handed me a warm roll 是「遞給我一個熱麵包」。留意 handed 結尾多出的一個音節。',
    ),
  ),
  Story(
    1,
    'The Usual, Please',
    '老樣子，謝謝',
    '生活',
    'A1',
    '一個人的咖啡，今天卻有兩杯。',
    [
      (
        english: 'Every morning, I order the same coffee.',
        chinese: '每天早上，我都點一樣的咖啡。',
        phrase: 'the same',
        note: '表示「相同的」時，same 前常有 the。',
      ),
      (
        english: 'Today, the man behind the counter just smiled.',
        chinese: '今天，櫃檯後的店員只是笑了笑。',
        phrase: 'behind the counter',
        note: '指櫃檯內側。站在櫃檯前點餐則可以說 at the counter。',
      ),
      (
        english: 'He put two cups in front of me.',
        chinese: '他在我面前放了兩杯。',
        phrase: 'in front of',
        note: '在某人或某物前面。連讀時，of 的母音很輕。',
      ),
      (
        english: 'One was for him. It was time for his break.',
        chinese: '一杯是他自己的。原來他休息的時間到了。',
        phrase: 'time for',
        note: '後面接名詞，像是 time for lunch。接動作則用 time to eat。',
      ),
    ],
    (
      cue: 1,
      options: ['corner', 'counter', 'curtain'],
      answer: 1,
      reason: 'counter 是櫃檯。留意第一個音節，和 count 的母音相同。',
    ),
  ),
  Story(
    5,
    'Lost in Kyoto',
    '在京都迷路的那天',
    '旅行',
    'A2',
    '一條走錯的巷子，一場意外的音樂會。',
    [
      (
        english: 'We took a wrong turn just after lunch.',
        chinese: '剛吃完午餐，我們就轉錯了彎。',
        phrase: 'took a wrong turn',
        note: '原形是 take a wrong turn。也可以用來暗示事情朝不好的方向發展。',
      ),
      (
        english: 'At the end of the street, someone was playing the piano.',
        chinese: '巷子盡頭，有人在彈鋼琴。',
        phrase: 'At the end of',
        note: '指空間或時間的盡頭。in the end 則指「到頭來」。',
      ),
      (
        english: 'We sat on a step and listened until the rain stopped.',
        chinese: '我們坐在台階上，一直聽到雨停。',
        phrase: 'until',
        note: '表示動作持續到某個時間點。這裡一直聽到雨停。',
      ),
      (
        english: 'I never did find that temple.',
        chinese: '我最後還是沒找到那座寺廟。',
        phrase: 'never did find',
        note: 'did 加強語氣，所以後面接原形 find，帶著一點遺憾。',
      ),
    ],
    (
      cue: 0,
      options: ['turn', 'train', 'tour'],
      answer: 0,
      reason: 'take a wrong turn 是「轉錯彎」。turn 和 train 的母音不同。',
    ),
  ),
  Story(
    3,
    'Why Waves Break',
    '海浪為什麼會碎？',
    '自然',
    'B1',
    '一朵浪花的旅程，從遠方的海面開始。',
    [
      (
        english: 'Far from shore, a wave can travel for days.',
        chinese: '在遠離海岸的地方，波浪可以傳上好幾天。',
        phrase: 'for days',
        note: 'for 加一段時間，表示某件事持續多久。',
      ),
      (
        english:
            'As the water gets shallower, the bottom of the wave slows down.',
        chinese: '水深變淺時，波浪底部的速度會慢下來。',
        phrase: 'gets shallower',
        note: 'get 加比較級表示逐漸變化。相反的說法是 gets deeper。',
      ),
      (
        english: 'The top keeps moving faster and tips forward.',
        chinese: '頂端仍然移動得比較快，於是向前傾倒。',
        phrase: 'keeps moving',
        note: 'keep 後面用動詞的 -ing 形式，表示持續做某個動作。',
      ),
      (
        english: 'That is the crash you hear from the beach.',
        chinese: '這就是你在海灘上聽到的拍岸聲。',
        phrase: 'the crash',
        note: '這裡指海浪撞擊時的巨響。也可以說 the crash of waves。',
      ),
    ],
    (
      cue: 1,
      options: ['shorter', 'slower', 'shallower'],
      answer: 2,
      reason: 'shallow 指水淺，gets shallower 就是水愈來愈淺。',
    ),
  ),
];
