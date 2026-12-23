import 'package:flutter_test/flutter_test.dart';
import 'package:gymlab/shared/widgets/exercise_media.dart';
import 'package:gymlab/shared/widgets/youtube/youtube.dart';

void main() {
  test('youTubeId reconoce los formatos comunes', () {
    const id = 'dQw4w9WgXcQ';
    for (final url in [
      'https://www.youtube.com/watch?v=$id',
      'https://youtube.com/watch?feature=share&v=$id',
      'https://youtu.be/$id?si=abc',
      'https://www.youtube.com/shorts/$id',
      'https://www.youtube-nocookie.com/embed/$id',
      'https://m.youtube.com/watch?v=$id&t=30s',
    ]) {
      expect(youTubeId(url), id, reason: url);
    }
    expect(youTubeId('https://x.supabase.co/storage/v1/video.mp4'), isNull);
    expect(youTubeId(null), isNull);
  });

  test('miniatura y reproductor sin cookies', () {
    expect(youTubeThumbnail('abc'), 'https://i.ytimg.com/vi/abc/hqdefault.jpg');
    expect(youTubeEmbedUrl('abc'),
        startsWith('https://www.youtube-nocookie.com/embed/abc?autoplay=1'));
  });

  test('mediaThumbnailUrl', () {
    expect(mediaThumbnailUrl('https://youtu.be/dQw4w9WgXcQ'),
        'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg');
    expect(mediaThumbnailUrl('https://x.com/a.gif'), 'https://x.com/a.gif');
    expect(mediaThumbnailUrl('https://x.com/a.mp4'), isNull);
  });
}
