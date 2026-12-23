import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import 'video_player_widget.dart';
import 'youtube/youtube.dart';

/// true si la URL es una animación o imagen (GIF de la biblioteca)
/// en lugar de un video.
bool isImageMediaUrl(String url) {
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? url.toLowerCase();
  return path.endsWith('.gif') ||
      path.endsWith('.webp') ||
      path.endsWith('.png') ||
      path.endsWith('.jpg') ||
      path.endsWith('.jpeg');
}

/// Miniatura para listas: la de YouTube, la propia imagen/GIF, o null
/// si es un video subido (se muestra un ícono de play).
String? mediaThumbnailUrl(String url) {
  final yt = youTubeId(url);
  if (yt != null) return youTubeThumbnail(yt);
  return isImageMediaUrl(url) ? url : null;
}

/// Muestra la demostración de un ejercicio: video de YouTube (se reproduce
/// al tocarlo), GIF/imagen de la biblioteca o video subido por el gimnasio.
class ExerciseMedia extends StatelessWidget {
  final String url;
  final bool autoPlay;
  final String? exerciseName;
  final String? thumbnailUrl;

  const ExerciseMedia({
    super.key,
    required this.url,
    this.autoPlay = false,
    this.exerciseName,
    this.thumbnailUrl,
  });

  @override
  Widget build(BuildContext context) {
    final yt = youTubeId(url);
    if (yt != null) {
      // Nunca arranca solo: se reproduce al tocar. Si deja de ser el
      // ejercicio en pantalla (autoPlay false), vuelve a la miniatura.
      return _YouTubeTapToPlay(
        videoId: yt,
        active: autoPlay,
        exerciseName: exerciseName,
      );
    }
    if (!isImageMediaUrl(url)) {
      return VideoPlayerWidget(
        videoUrl: url,
        autoPlay: autoPlay,
        muted: true,
        looping: true,
        exerciseName: exerciseName,
        thumbnailUrl: thumbnailUrl,
        showFullscreenButton: true,
      );
    }
    // Las animaciones de técnica suelen venir sobre fondo blanco:
    // se respeta ese fondo para que el dibujo se lea bien.
    return Semantics(
      image: true,
      label: exerciseName == null
          ? 'Demostración del ejercicio'
          : 'Demostración de $exerciseName',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ColoredBox(
          color: Colors.white,
          child: Image.network(
            url,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            loadingBuilder: (_, child, progress) => progress == null
                ? child
                : SizedBox(
                    height: 200,
                    child: Center(
                      child: CircularProgressIndicator(
                        valueColor:
                            AlwaysStoppedAnimation<Color>(AppColors.primary),
                      ),
                    ),
                  ),
            errorBuilder: (_, __, ___) => SizedBox(
              height: 120,
              child: Center(
                child: Icon(Icons.image_not_supported_outlined,
                    color: AppColors.textSecondary, size: 36),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _YouTubeTapToPlay extends StatefulWidget {
  final String videoId;
  final bool active;
  final String? exerciseName;

  const _YouTubeTapToPlay({
    required this.videoId,
    required this.active,
    this.exerciseName,
  });

  @override
  State<_YouTubeTapToPlay> createState() => _YouTubeTapToPlayState();
}

class _YouTubeTapToPlayState extends State<_YouTubeTapToPlay> {
  bool _playing = false;

  @override
  void didUpdateWidget(covariant _YouTubeTapToPlay old) {
    super.didUpdateWidget(old);
    // Cambió de ejercicio o de video: se detiene
    if ((old.active && !widget.active) || old.videoId != widget.videoId) {
      _playing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: _playing
            ? buildYouTubeEmbed(widget.videoId)
            : Semantics(
                button: true,
                label: widget.exerciseName == null
                    ? 'Reproducir video de técnica'
                    : 'Reproducir técnica de ${widget.exerciseName}',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _playing = true),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(
                        color: Colors.black,
                        child: Image.network(
                          youTubeThumbnail(widget.videoId),
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => const SizedBox(),
                        ),
                      ),
                      // Oscurece un poco para que el botón se lea
                      const ColoredBox(color: Color(0x40000000)),
                      Center(
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(Icons.play_arrow_rounded,
                              size: 40, color: AppColors.onPrimary),
                        ),
                      ),
                      Positioned(
                        left: 12,
                        bottom: 10,
                        child: Text(
                          'Ver técnica',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            shadows: const [
                              Shadow(blurRadius: 6, color: Colors.black)
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}
