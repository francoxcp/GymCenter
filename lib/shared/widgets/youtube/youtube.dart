/// Videos de YouTube para la técnica de los ejercicios.
library;

export 'youtube_embed_stub.dart'
    if (dart.library.js_interop) 'youtube_embed_web.dart';

final _ytPatterns = [
  RegExp(r'youtu\.be/([A-Za-z0-9_-]{11})'),
  RegExp(r'youtube(?:-nocookie)?\.com/(?:watch\?(?:.*&)?v=|embed/|shorts/|live/)([A-Za-z0-9_-]{11})'),
];

/// Id del video si la URL es de YouTube; null si no lo es.
String? youTubeId(String? url) {
  if (url == null) return null;
  for (final p in _ytPatterns) {
    final m = p.firstMatch(url);
    if (m != null) return m.group(1);
  }
  return null;
}

/// Miniatura oficial del video (480×360).
String youTubeThumbnail(String id) => 'https://i.ytimg.com/vi/$id/hqdefault.jpg';

/// URL del reproductor sin cookies, listo para reproducirse dentro de la app.
String youTubeEmbedUrl(String id) =>
    'https://www.youtube-nocookie.com/embed/$id'
    '?autoplay=1&playsinline=1&rel=0&modestbranding=1';
